use super::*;
use std::io::{Read, Write};
use std::net::TcpListener;

fn tmp() -> PathBuf {
    static N: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let p = std::env::temp_dir().join(format!("aipt-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
    std::fs::create_dir_all(p.join("home/notes")).unwrap();
    p
}
/// Fake server that gives the next reply for every request and returns the requests.
fn server(replies: Vec<String>) -> (u16, Receiver<Value>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let (tx, rx) = channel();
    let port = l.local_addr().unwrap().port();
    std::thread::spawn(move || for a in replies {
        let (mut s, _) = l.accept().unwrap();
        let (mut b, mut buf) = (Vec::new(), [0u8; 4096]);
        loop {
            let n = s.read(&mut buf).unwrap(); b.extend(&buf[..n]);
            let t = String::from_utf8_lossy(&b).to_string();
            if let Some(i) = t.find("\r\n\r\n") {
                let len: usize = t[..i].lines().find_map(|l| l.to_lowercase().strip_prefix("content-length: ").map(String::from)).unwrap().parse().unwrap();
                if b.len() >= i + 4 + len { tx.send(serde_json::from_slice(&b[i + 4..]).unwrap()).unwrap(); break; }
            }
        }
        // Send in small pieces, right through characters.
        for c in a.as_bytes().chunks(7) { if s.write_all(c).is_err() { break } }
        if a.contains("HANG") { std::thread::sleep(Duration::from_secs(5)); }
    });
    (port, rx)
}
fn sse(parts: &[Value]) -> String {
    let mut s = "HTTP/1.0 200 OK\r\nContent-type: text/event-stream\r\n\r\n: keepalive 1/2\n\n".to_string();
    for d in parts { s += &format!("data: {}\n\n", json!({"choices":[{"delta":d}]})); }
    s + "data: {\"choices\":[],\"usage\":{\"completion_tokens\":5}}\n\ndata: [DONE]\n\n"
}
fn call(name: &str, args: Value) -> Value { json!({"role":"assistant","tool_calls":[{"id":"x1","type":"function","index":0,"function":{"name":name,"arguments":args.to_string()}}]}) }
fn cfg(p: &std::path::Path) -> Cfg {
    use std::os::unix::fs::PermissionsExt;
    let llm = p.join("llm");
    std::fs::write(&llm, "#!/bin/sh\necho 'Actief: standaard (org/model) op :8800'\n").unwrap();
    std::fs::set_permissions(&llm, std::fs::Permissions::from_mode(0o755)).unwrap();
    Cfg { map: p.join("map"), notes: p.join("home/notes"), home: p.join("home"), llm }
}
/// Question to the test model on this port.
fn ask(port: u16, text: &str) -> Value { json!({"t":"ask","text":text,"ai":{"kind":"llm","url":format!("http://127.0.0.1:{port}/v1")}}) }
fn local() -> model::Choice { model::Choice::read(&json!({"kind":"llm"})) }
fn until(rx: &Receiver<Value>, t: &str) -> Value {
    loop { let v = rx.recv_timeout(Duration::from_secs(8)).expect(t); if v["t"] == t { return v } assert!(v["t"] != "error", "{v}"); }
}

#[test] fn read_status() {
    assert_eq!(model::active("Actief: unrestricted (a/b) op :8800\nKeuze: x").as_deref(), Some("a/b"));
    assert_eq!(model::active("Geen model actief.\nKeuze: (x)"), None);
}
#[test] fn conversation_with_tool_and_memory() {
    let p = tmp();
    let (port, req) = server(vec![sse(&[call("remember", json!({"fact":"Drinks tea  without sugar"}))]), sse(&[json!({"content":"Olé "}), json!({"content":"moment ☕"})]), sse(&[json!({"content":"ok"})])]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    m.task(&ask(port, "remember this")).unwrap();
    assert_eq!(until(&rx, "tool")["name"], "remember");
    until(&rx, "done");
    let g = std::fs::read_to_string(p.join("map/Memory.md")).unwrap();
    assert!(g.ends_with("- Drinks tea without sugar\n"));
    let (r1, r2) = (req.recv().unwrap(), req.recv().unwrap());
    assert_eq!(r1["model"], "org/model");
    assert!(r1["messages"][0]["content"].as_str().unwrap().contains("(nothing yet)"));
    assert_eq!(r2["messages"][3]["role"], "tool");
    m.busy.take().unwrap().thread.join().unwrap();
    // A new conversation knows the memory, and the old conversation is kept and can be found.
    m.task(&json!({"t":"new"})).unwrap();
    m.task(&ask(port, "what do I drink?")).unwrap();
    until(&rx, "done");
    assert!(req.recv().unwrap()["messages"][0]["content"].as_str().unwrap().contains("tea without sugar"));
    let l = m.db.list("moment ☕").unwrap();
    assert_eq!((l.len(), l[0]["title"].as_str()), (1, Some("remember this")));
    assert_eq!(m.db.messages(1).unwrap()[3]["content"], "Olé moment ☕");
}
#[test] fn approval_needed_and_stale_approval_ignored() {
    for yes in [false, true] {
        let p = tmp();
        let (port, _req) = server(vec![sse(&[call("note_create", json!({"title":"../../Plan A!","text":"content"}))]), sse(&[json!({"content":"done"})])]);
        let (tx, rx) = channel();
        let mut m = Engine::new(cfg(&p), tx).unwrap();
        m.task(&ask(port, "create")).unwrap();
        let a = until(&rx, "approval");
        assert!(a["detail"].as_str().unwrap().contains("content"));
        let f = p.join("home/notes/plan-a.md");
        m.task(&json!({"t":"approval","nr":99,"yes":true})).unwrap();
        std::thread::sleep(Duration::from_millis(300));
        assert!(!f.exists());
        m.task(&json!({"t":"approval","nr":a["nr"],"yes":yes})).unwrap();
        until(&rx, "done");
        assert_eq!(f.exists(), yes);
    }
}
#[test] fn stopping_keeps_what_was_there() {
    let p = tmp();
    let half = sse(&[json!({"content":"half HANG"})]).split("data: {\"choices\":[],").next().unwrap().to_string();
    let (port, _r) = server(vec![half]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    m.task(&ask(port, "a")).unwrap();
    until(&rx, "chunk");
    assert!(m.task(&ask(port, "b")).is_err());
    let t = std::time::Instant::now();
    m.task(&json!({"t":"stop"})).unwrap();
    assert_eq!(until(&rx, "done")["stopped"], true);
    assert!(t.elapsed() < Duration::from_secs(1));
    assert_eq!(m.db.messages(1).unwrap()[1]["content"], "half HANG");
}
#[test] fn files_are_protected() {
    let p = tmp(); let c = cfg(&p); let t = p.join("home");
    for d in [".ssh", "Library", "work"] { std::fs::create_dir_all(t.join(d)).unwrap(); }
    for f in [".ssh/config", "Library/x.txt", "work/.env", "work/api-token.txt", "work/ok.txt", "notes/n.md"] { std::fs::write(t.join(f), "x").unwrap(); }
    std::fs::write(p.join("outside.txt"), "x").unwrap();
    std::os::unix::fs::symlink(t.join(".ssh/config"), t.join("notes/sneaky.md")).unwrap();
    for f in ["~/.ssh/config", "~/Library/x.txt", "~/work/.env", "~/work/api-token.txt", "sneaky.md", "../../outside.txt", "/etc/hosts", "~/work"] { assert!(tools::permitted(&c, f).is_err(), "{f}"); }
    for f in ["n.md", "~/work/ok.txt"] { assert!(tools::permitted(&c, f).is_ok(), "{f}"); }
}
#[test] fn shorten_starts_at_a_question() {
    let m = |r: &str, n: usize| json!({"role":r,"content":"x".repeat(n)});
    let b = vec![m("user", 500), m("assistant", 500), m("user", 50), m("tool", 50), m("assistant", 50)];
    assert_eq!(shorten(&b, 600).len(), 3);
    assert_eq!(shorten(&b, 100_000).len(), 5);
    let big = vec![m("user", 10), m("user", 10), m("tool", 9000)];
    assert_eq!(shorten(&big, 100).len(), 2);
}
#[test] fn wrong_field_name_and_empty_answer() {
    assert_eq!(tools::fields(&local(), "note_create", json!({"text":"b","title":"a"})), json!({"title":"a","text":"b"}));
    assert_eq!(tools::fields(&local(), "note_create", json!({"x":"b","y":"a"})), json!({"x":"b","y":"a"}));
    let p = tmp();
    let (port, req) = server(vec![sse(&[call("remember", json!({"fact":"Dog is called Boris"}))]), sse(&[]), sse(&[call("mac_status", json!({}))]), sse(&[]), sse(&[json!({"content":"23%"})])]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    m.task(&ask(port, "a")).unwrap();
    until(&rx, "done");
    assert_eq!(m.db.messages(1).unwrap()[3]["content"], "Remembered: Dog is called Boris");
    m.busy.take().unwrap().thread.join().unwrap();
    m.task(&ask(port, "b")).unwrap();
    assert_eq!(until(&rx, "chunk")["text"], "23%");
    let r: Vec<Value> = req.iter().collect();
    assert!(r[3]["tools"].is_array() && r[4]["tools"].is_null());
}
#[test] fn search_with_several_words() {
    let p = tmp(); let c = cfg(&p);
    std::fs::write(c.notes.join("a.md"), "address of the shop").unwrap();
    std::fs::write(c.notes.join("b.md"), "x\ngrandma's router has address 10.9.8.7").unwrap();
    let u = tools::notes_search(&c.notes, "grandma router address").unwrap();
    assert!(u.starts_with("b.md\n  2: grandma"), "{u}");
    let d = db::Db::open(&c.map).unwrap();
    let (a, b) = (d.new("one").unwrap(), d.new("two").unwrap());
    d.save(a, &json!({"role":"user","content":"The quote for Jansen is ready"})).unwrap();
    assert_eq!(d.search("jansen quote", b).unwrap().len(), 1);
    assert!(d.search("jansen quote", a).unwrap().is_empty());
}
#[test] fn attachment_is_sent_and_stays_separate() {
    let p = tmp();
    let (port, req) = server(vec![sse(&[json!({"content":"ok"})])]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    m.task(&json!({"t":"ask","text":"what does it say?","ai":{"kind":"llm","url":format!("http://127.0.0.1:{port}/v1")},"attachments":[{"name":"a.txt","text":"é".repeat(20_000)},{"name":"b.txt","text":"short"}]})).unwrap();
    until(&rx, "notice"); until(&rx, "done");
    let r = req.recv().unwrap(); let u = &r["messages"][1];
    let c = u["content"].as_str().unwrap();
    assert!(c.starts_with("what does it say?") && c.contains("[Attachment: b.txt]\nshort") && c.chars().count() < 8000);
    assert!(u["shown"].is_null() && u["attachments"].is_null());
    let b = m.db.messages(1).unwrap();
    assert_eq!((b[0]["shown"].as_str(), b[0]["attachments"][0].as_str()), (Some("what does it say?"), Some("a.txt")));
}
#[test] fn app_tools_go_through_the_app() {
    let p = tmp();
    let (port, req) = server(vec![sse(&[call("calendar_read", json!({"from":"2026-12-24","until":"2026-12-24"}))]), sse(&[call("task_create", json!({"title":"Call","date":""}))]), sse(&[json!({"content":"ok"})])]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    m.task(&ask(port, "a")).unwrap();
    let a = until(&rx, "app"); assert_eq!(a["args"]["from"], "2026-12-24");
    m.task(&json!({"t":"app","nr":a["nr"],"text":"10:00 Dentist"})).unwrap();
    let k = until(&rx, "approval");       // adding a task asks for approval first
    m.task(&json!({"t":"approval","nr":k["nr"],"yes":true})).unwrap();
    let a = until(&rx, "app"); assert_eq!(a["name"], "task_create");
    m.task(&json!({"t":"app","nr":a["nr"],"text":"Added"})).unwrap();
    until(&rx, "done"); req.recv().unwrap();
    assert_eq!(req.recv().unwrap()["messages"][3]["content"], "10:00 Dentist");
}

#[test] fn cloud_gets_nothing_personal_without_consent() {
    let k = |v: Value| model::Choice::read(&v);
    let names = |k: &model::Choice| tools::list(k).as_array().unwrap().iter().map(|f| f["function"]["name"].as_str().unwrap().to_string()).collect::<Vec<_>>();
    assert_eq!(names(&k(json!({"kind":"openai","key":"x","vpn":["dc"]}))), ["mac_status", "website_open"]);
    assert_eq!(names(&k(json!({"kind":"openai","key":"x","vpn":["dc"],"personal":true}))).len(), 12);
    for (u, local) in [("http://127.0.0.1:11434/v1", true), ("http://localhost/v1", true), ("http://localhost.evil.com/v1", false), ("http://127.0.0.1:80@evil.com/v1", false), ("http://127.0.0.1.evil.com", false), ("http://192.168.1.4:8080/v1", false)] {
        assert_eq!(k(json!({"kind":"server","url":u})).personal, local, "{u}");
    }
    // The memory stays home too, and every provider gets the request in its own format.
    let p = tmp(); std::fs::create_dir_all(p.join("map")).unwrap(); std::fs::write(p.join("map/Memory.md"), "- SECRET fact\n").unwrap();
    for kind in ["openai", "anthropic", "gemini", "xai"] {
        let (port, req) = server(vec!["HTTP/1.0 401 Unauthorized\r\nContent-Type: application/json\r\n\r\n{\"error\":{\"message\":\"bad key sk-secret-123\"}}".into()]);
        let (tx, rx) = channel();
        let mut m = Engine::new(cfg(&p), tx).unwrap();
        m.task(&json!({"t":"ask","text":"hoi","ai":{"kind":kind,"key":"sk-secret-123","url":format!("http://127.0.0.1:{port}/v1")}})).unwrap();
        let f = loop { let v = rx.recv_timeout(Duration::from_secs(8)).unwrap(); if v["t"] == "error" { break v } };
        assert!(f["text"].as_str().unwrap().contains("key") && !f.to_string().contains("sk-secret"), "{kind} {f}");
        let r = req.recv().unwrap().to_string();
        assert!(r.contains("hoi") && !r.contains("SECRET") && !r.contains("notes_search"), "{kind}");
    }
}
#[test] fn history_with_tools_stays_valid() {
    let b = model::messages(&[json!({"role":"user","content":"a"}), json!({"role":"assistant","content":"","tool_calls":[{"id":"x","function":{"name":"mac_status","arguments":"{}"}}]}), json!({"role":"tool","tool_call_id":"x","content":"ok"}), json!({"role":"tool","tool_call_id":"unknown","content":"gone"}), json!({"role":"assistant","content":"b"})]);
    assert_eq!(b.len(), 4);
    assert_eq!(b[1].tool_calls().count(), 1);
}

#[test] fn local_conversation_never_goes_online() {
    let p = tmp();
    let (port, req) = server(vec![sse(&[json!({"content":"ok"})])]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    m.task(&ask(port, "secret")).unwrap(); until(&rx, "done"); req.recv().unwrap();
    std::thread::sleep(Duration::from_millis(100));
    for personal in [false, true] {
        m.task(&json!({"t":"ask","text":"and now?","ai":{"kind":"openai","key":"x","url":format!("http://127.0.0.1:{port}/v1"),"personal":personal}})).unwrap();
        let f = loop { let v = rx.recv_timeout(Duration::from_secs(5)).unwrap(); if v["t"] == "error" { break v } };
        assert!(f["text"].as_str().unwrap().contains("new conversation"));
    }
    assert!(req.try_recv().is_err());
    let cloud = model::Choice::read(&json!({"kind":"openai","personal":true}));
    assert!(!tools::list(&cloud).to_string().contains("conversations_search") && tools::list(&local()).to_string().contains("conversations_search"));
}

#[test] fn apple_only_gets_fitting_tools() {
    let names = |q: &[&str]| { let b: Vec<Value> = q.iter().map(|q| json!({"role":"user","content":q})).collect(); tools::fitting(&tools::list(&model::Choice::read(&json!({"kind":"apple"}))), &b).as_array().unwrap().iter().map(|f| f["function"]["name"].as_str().unwrap().to_string()).collect::<Vec<_>>() };
    assert!(names(&["Leg uit wat een firewall doet"]).is_empty());
    assert!(names(&["Vat samen: de vergadering is morgen"]).is_empty());
    assert_eq!(names(&["Wat staat er morgen in mijn agenda?"]), ["calendar_read"]);
    assert_eq!(names(&["Wat staat er in mijn agenda?", "en vrijdag?"]), ["calendar_read"]);
    assert_eq!(names(&["Zet op mijn takenlijst: bank bellen"]), ["tasks_read", "task_create"]);
}
#[test] fn apple_through_the_app() {
    let p = tmp(); let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    let ai = json!({"kind":"apple"});
    m.task(&json!({"t":"ask","text":"Remember that I drink tea","ai":ai})).unwrap();
    let a = until(&rx, "apple"); let nr = a["nr"].clone();
    assert_eq!(a["tools"].as_array().unwrap().len(), 2);
    m.task(&json!({"t":"apple","nr":nr,"kind":"tool","id":7,"name":"remember","args":"{\"fact\":\"Drinks tea\"}"})).unwrap();
    assert_eq!(until(&rx, "apple_out")["id"], 7);
    m.task(&json!({"t":"apple","nr":nr,"kind":"tool","id":8,"name":"website_open","args":"{}"})).unwrap();      // not offered
    assert!(until(&rx, "apple_out")["text"].as_str().unwrap().contains("ailed") || !*ENGLISH);
    m.task(&json!({"t":"apple","nr":nr,"kind":"chunk","text":"Remembered."})).unwrap();
    m.task(&json!({"t":"apple","nr":nr,"kind":"done"})).unwrap();
    until(&rx, "done");
    assert!(std::fs::read_to_string(p.join("map/Memory.md")).unwrap().contains("Drinks tea"));
    m.busy.take().unwrap().thread.join().unwrap();
    // The memory goes along, and this conversation is local: it may not go online afterwards.
    m.task(&json!({"t":"ask","text":"What do I drink?","ai":ai})).unwrap();
    let a = until(&rx, "apple"); assert!(a["system"].as_str().unwrap().contains("Drinks tea"));
    m.task(&json!({"t":"stop"})).unwrap(); until(&rx, "apple_stop"); assert_eq!(until(&rx, "done")["stopped"], true);
    m.busy.take().unwrap().thread.join().unwrap();
    m.task(&json!({"t":"ask","text":"x","ai":{"kind":"openai","key":"k"}})).unwrap();
    loop { let v = rx.recv_timeout(Duration::from_secs(5)).unwrap(); if v["t"] == "error" { break } assert!(v["t"] != "id"); }
}

#[test] fn bot_only_gets_what_it_may_use() {
    let bot = |allowed: Value| model::Bot::read(&json!({"id":"b","name":"Bot","task":"Do something","allowed":allowed}));
    let names = |ai: Value, allowed: Value| { let mut k = model::Choice::read(&ai); k.bot = bot(allowed); (tools::list(&k).as_array().unwrap().iter().map(|f| f["function"]["name"].as_str().unwrap().to_string()).collect::<Vec<_>>(), tools::lacking(&k)) };
    assert!(names(json!({"kind":"llm"}), json!([])).0.is_empty());
    assert_eq!(names(json!({"kind":"llm"}), json!(["tasks", "nonsense"])).0, ["tasks_read", "task_create"]);
    // A bot never gives an online provider more than the user allows there.
    let (n, missing) = names(json!({"kind":"openai","key":"x"}), json!(["calendar", "notes", "memory", "mac"]));
    assert_eq!(n, ["mac_status"]); assert_eq!(missing.len(), 3);
    // Every tool belongs to a right, otherwise a bot could never get it.
    assert!(tools::list(&model::Choice::read(&json!({"kind":"llm","vpn":["a"]}))).as_array().unwrap().iter().all(|f| !tools::group(f["function"]["name"].as_str().unwrap()).is_empty()));
    assert!(model::Bot::read(&json!({"name":"x","task":"  "})).is_none() && model::Bot::read(&Value::Null).is_none());
}
#[test] fn bot_reads_first_and_follows_its_task() {
    let p = tmp(); std::fs::create_dir_all(p.join("map")).unwrap(); std::fs::write(p.join("map/Memory.md"), "- SECRET fact\n").unwrap();
    let (port, req) = server(vec![sse(&[json!({"content":"You have a dentist appointment."})]), sse(&[json!({"content":"Nothing."})])]);
    let (tx, rx) = channel();
    let mut m = Engine::new(cfg(&p), tx).unwrap();
    let mut v = ask(port, "What is on today?"); v["bot"] = json!({"id":"b1","name":"Morning","task":"Give a BRIEFING","allowed":["calendar"]});
    m.task(&v).unwrap();
    let a = until(&rx, "app"); assert_eq!(a["name"], "calendar_read");
    m.task(&json!({"t":"app","nr":a["nr"],"text":"10:00 Dentist"})).unwrap();
    until(&rx, "done");
    let r = req.recv().unwrap().to_string();
    assert!(r.contains("BRIEFING") && r.contains("10:00 Dentist") && !r.contains("SECRET") && !r.contains("task_create") && !r.contains("calendar_read"), "{r}");
    m.busy.take().unwrap().thread.join().unwrap();
    // For the second question it does not read ahead again, but it can ask for the calendar itself.
    v["text"] = json!("and tomorrow?"); m.task(&v).unwrap(); until(&rx, "done");
    assert!(req.recv().unwrap().to_string().contains("calendar_read"));
    let d = db::Db::open(&p.join("map")).unwrap();
    let g = d.list("").unwrap(); assert_eq!(g[0]["title"], "Morning: What is on today?");
    assert_eq!(d.messages(g[0]["id"].as_i64().unwrap()).unwrap()[0]["bot"], "b1");
}


// Sprint 01A: storage diagnostics and reopen must work without changing user data.
#[test]
fn storage_open_reports_the_failed_directory() {
    let p = tmp();
    let blocker = p.join("not-a-directory");
    std::fs::write(&blocker, b"fixture").unwrap();
    let target = blocker.join("Assistant");
    let err = db::Db::open(&target).err().expect("invalid data path must fail");
    assert!(err.contains(&target.display().to_string()), "missing storage path: {err}");
    std::fs::remove_dir_all(p).unwrap();
}

#[test]
fn storage_reopen_preserves_history_and_private_modes() {
    use std::os::unix::fs::PermissionsExt;
    let p = tmp();
    let map = p.join("Assistant");
    let id;
    let msg = json!({"role":"user","content":"storage regression"});
    {
        let d = db::Db::open(&map).unwrap();
        id = d.new("storage regression").unwrap();
        d.save(id, &msg).unwrap();
    }
    {
        let d = db::Db::open(&map).unwrap();
        assert_eq!(d.messages(id).unwrap(), vec![msg]);
        assert_eq!(std::fs::metadata(&map).unwrap().permissions().mode() & 0o777, 0o700);
        assert_eq!(std::fs::metadata(map.join("conversations.sqlite")).unwrap().permissions().mode() & 0o777, 0o600);
    }
    std::fs::remove_dir_all(p).unwrap();
}


#[test]
fn storage_does_not_change_permissions_of_non_database_directory() {
    use std::os::unix::fs::PermissionsExt;
    let p = tmp();
    let map = p.join("Assistant");
    let wrong = map.join("conversations.sqlite");
    std::fs::create_dir_all(&wrong).unwrap();
    std::fs::set_permissions(&wrong, std::fs::Permissions::from_mode(0o755)).unwrap();
    let err = db::Db::open(&map).err().expect("directory cannot be a database");
    assert!(err.contains("expected a regular file"), "{err}");
    assert_eq!(std::fs::metadata(&wrong).unwrap().permissions().mode() & 0o777, 0o755);
    std::fs::remove_dir_all(p).unwrap();
}
