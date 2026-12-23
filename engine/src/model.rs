//! Talks to the chosen language model through the Laravel AI SDK for Rust: local or with the user's own key.
use crate::{l, tools, Turn};
use futures_util::StreamExt;
use laravel::ai::{self, Event, Message, Model, Tool, ToolCall, ToolOutput, ToolResult, Tools};
use laravel::config::ai::{Ai as AiConfig, Anthropic, Gemini, OpenAi, OpenAiCompatible, ProviderConfig, Xai};
use serde_json::{json, Value};
use std::sync::{atomic::Ordering, Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};

/// The user's choice; comes from the app with every question. The key stays in memory and is stored nowhere.
#[derive(Clone, Default)]
pub struct Choice { pub kind: String, pub url: String, pub model: String, pub temperature: Option<f64>, key: String, pub personal: bool, pub vpn: Vec<String>, pub mode: String, pub functions: Arc<Vec<crate::extend::Function>>, pub bot: Option<Bot>, pub preread: Option<String> }
/// Assistant with a fixed task. `allowed` holds the groups of tools the user switched on.
#[derive(Clone, Default)]
pub struct Bot { pub id: String, pub name: String, pub task: String, pub allowed: Vec<String>, pub apps: Vec<String> }
impl Bot {
    pub fn read(v: &Value) -> Option<Self> {
        let s = |k: &str| v[k].as_str().unwrap_or("").trim().to_string();
        let l = |k: &str| v[k].as_array().into_iter().flatten().filter_map(|x| x.as_str().map(String::from)).collect::<Vec<_>>();
        (!s("task").is_empty()).then(|| Bot { id: s("id"), name: s("name"), task: s("task").chars().take(4_000).collect(), allowed: l("allowed"), apps: l("apps") })
    }
}
impl Choice {
    pub fn read(v: &Value) -> Self {
        let s = |k: &str| v[k].as_str().unwrap_or("").trim().to_string();
        let k = Choice { kind: s("kind"), url: s("url"), model: s("model"), key: s("key"), mode: s("mode"), personal: v["personal"] == true, temperature: v["temperature"].as_f64().filter(|t| (0.0..=1.0).contains(t)),
            vpn: v["vpn"].as_array().map(|l| l.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default(), ..Default::default() };
        let local = k.local();
        Choice { personal: k.personal || local, ..k }
    }
    /// Local means: the address really is this Mac. A server elsewhere at home or online does not count as local.
    pub fn local(&self) -> bool {
        if matches!(self.kind.as_str(), "llm" | "apple") { return true; }
        let Some(r) = self.url.strip_prefix("http://").or_else(|| self.url.strip_prefix("https://")) else { return false };
        let host = r.split('/').next().unwrap_or("");
        self.kind == "server" && !host.contains('@') && ["127.0.0.1", "localhost", "[::1]"].iter().any(|h| host == *h || host.strip_prefix(h).is_some_and(|p| p.starts_with(':')))
    }
    /// What a conversation can contain: 0 only what the user typed, 1 also personal data with consent, 2 local.
    pub fn reach(&self) -> u64 { if self.local() { 2 } else { self.personal as u64 } }
    fn provider(&self) -> Result<ProviderConfig, String> {
        let k = &self.key;
        if !matches!(self.kind.as_str(), "llm" | "server") && k.is_empty() { return Err(l("Vul eerst je sleutel in bij Instellingen > AI.", "Add your API key in Settings > AI first.")); }
        // Test address for the tests; the app never sends an address here.
        macro_rules! met { ($p:expr) => {{ let p = $p; if self.url.is_empty() { p.into() } else { p.base_url(&self.url).into() } }} }
        Ok(match self.kind.as_str() {
            "openai" => met!(OpenAi::with_api_key(k)),
            "anthropic" => met!(Anthropic::with_api_key(k)),
            "gemini" => met!(Gemini::with_api_key(k)),
            "xai" => met!(Xai::with_api_key(k)),
            "llm" | "server" if !self.url.is_empty() => { let p = OpenAiCompatible::new(&self.url); if k.is_empty() { p.into() } else { p.api_key(k).into() } }
            _ => return Err(l("Kies eerst een model.", "Choose a model first.")),
        })
    }
}

/// The model running now. Sending another name would make the server load a second model.
pub fn active(status: &str) -> Option<String> {
    let l = status.lines().find(|l| l.starts_with("Actief: "))?;
    let (a, b) = (l.find('(')?, l.find(')')?);
    (a < b).then(|| l[a + 1..b].to_string())
}

static ENGINE: LazyLock<(tokio::runtime::Runtime, laravel::Application)> = LazyLock::new(|| {
    let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(1).enable_all().build().expect("runtime");
    let app = { let _in = rt.enter(); laravel::Application::configure().with_env("APP_ENV", "production").with_env("LOG_CHANNEL", "null").with_config(|c, _| { c.set(AiConfig::default()); }).create() };
    (rt, app)
});

/// Stored messages (OpenAI format) to messages of the SDK.
pub fn messages(b: &[Value]) -> Vec<Message> {
    let s = |v: &Value| v.as_str().unwrap_or("").to_string();
    let args = |v: &Value| match v { Value::String(t) => serde_json::from_str(t).unwrap_or(json!({})), Value::Null => json!({}), v => v.clone() };
    let mut calls: Vec<ToolCall> = vec![];
    b.iter().filter_map(|m| Some(match m["role"].as_str()? {
        "user" => Message::user(s(&m["content"])),
        "assistant" => {
            calls = m["tool_calls"].as_array().map(|l| l.iter().map(|c| ToolCall { id: s(&c["id"]), name: s(&c["function"]["name"]), arguments: args(&c["function"]["arguments"]), result_id: c["result_id"].as_str().map(String::from) }).collect()).unwrap_or_default();
            Message::assistant_step(s(&m["content"]), String::new(), calls.clone(), vec![], None)
        }
        "tool" => {
            let c = calls.iter().find(|c| m["tool_call_id"] == c.id.as_str())?;
            Message::tool_results(vec![ToolResult { id: c.id.clone(), name: c.name.clone(), arguments: c.arguments.clone(), output: ToolOutput::text(s(&m["content"])), result_id: c.result_id.clone(), failed: false, denied: false }])
        }
        _ => return None,
    })).collect()
}

#[derive(Default)]
pub struct Outcome { pub text: String, pub action: Option<String>, pub new: Vec<Value>, pub tokens: u64, pub sec: f64, pub problem: Option<String> }

/// One step of the model: text, tool calls and their outcome. Every call always gets an outcome, or the conversation is invalid later.
#[derive(Default)]
struct SetupStep { text: String, calls: Vec<ToolCall>, out: Vec<(String, String)>, first_at: Option<Instant> }
impl SetupStep {
    fn rounding(&mut self, u: &mut Outcome) {
        let s = std::mem::take(self);
        if !s.text.is_empty() || !s.calls.is_empty() {
            let mut m = json!({"role":"assistant","content":s.text});
            if !s.calls.is_empty() { m["tool_calls"] = s.calls.iter().map(|c| json!({"id":c.id,"type":"function","result_id":c.result_id,"function":{"name":c.name,"arguments":c.arguments.to_string()}})).collect(); }
            u.new.push(m);
        }
        if !s.calls.is_empty() || !s.text.is_empty() { u.action = None; }      // an empty step after an action does not erase the outcome
        for c in &s.calls {
            let t = s.out.iter().find(|r| r.0 == c.id).map(|r| r.1.clone()).unwrap_or_else(|| l("Gestopt door de gebruiker.", "Stopped by the user."));
            u.action = if tools::is_action(&c.name) { Some(t.clone()) } else if c.name.starts_with("screen_") && t.starts_with("Done: ") { Some(l("De laatste stap in de app is uitgevoerd. Controleer op het scherm of alles klopt.", "The last step in the app was done. Check on the screen that everything is right.")) } else { None };
            u.new.push(json!({"role":"tool","tool_call_id":c.id,"name":c.name,"content":t}));
        }
        u.text = s.text;
    }
}

pub fn ask(turn: &Arc<Mutex<Turn>>, choice: &Choice, system: &str, b: &[Value], conversation: i64, with_tools: bool) -> Result<Outcome, String> {
    let (out, stop, cfg) = { let b = turn.lock().unwrap(); (b.out.clone(), b.stop.clone(), b.cfg.clone()) };
    if choice.kind == "apple" { return apple(turn, choice, system, b, conversation, with_tools); }
    let mut choice = choice.clone();
    if choice.kind == "llm" {
        choice.model = active(&tools::exec(&cfg.llm.to_string_lossy(), &["status"])).ok_or_else(|| l("Er draait geen model. Kies er eerst een.", "No model is running. Choose one first."))?;
    }
    let mut p = ai::agent(system).provider(choice.provider()?).messages(messages(b)).max_steps(crate::max_rounds(&choice)).tool_call_concurrency(1).timeout(Duration::from_secs(900));
    p = match choice.model.as_str() { "" | "balanced" => p.model(Model::Balanced), "quick" => p.model(Model::Cheapest), "slim" => p.model(Model::Smartest), m => p.model(m) };
    if matches!(choice.kind.as_str(), "llm" | "server") { p = p.temperature(choice.temperature.unwrap_or(0.6) as _).max_tokens(2048); }
    if with_tools {
        let mut t = Tools::new();
        for f in tools::without_preread(&tools::list(&choice), choice.preread.is_some()).as_array().into_iter().flatten().map(|f| &f["function"]) {
            let (name, turn, k) = (f["name"].as_str().unwrap_or("").to_string(), turn.clone(), choice.clone());
            t = t.with(Tool::dynamic(name.clone(), f["description"].as_str().unwrap_or(""), f["parameters"].clone(), move |_c, a| {
                let (name, turn, k) = (name.clone(), turn.clone(), k.clone());
                async move {     // own thread: a tool may wait for approval without holding up the text
                    let r = tokio::task::spawn_blocking(move || tools::perform(&mut turn.lock().unwrap_or_else(|e| e.into_inner()), conversation, &name, &tools::fields(&k, &name, a))).await;
                    Ok(ToolOutput::text(r.unwrap_or_else(|_| l("Mislukt: de tool stopte onverwacht.", "Failed: the tool stopped unexpectedly."))))
                }
            }));
        }
        p = p.tools(t);
    }
    let notify = |v: Value| { let _ = out.send(v); };
    let (rt, app) = &*ENGINE;
    Ok(rt.block_on(app.scope(async || {
        let (mut s, mut u, mut st) = (p.stream(), Outcome::default(), SetupStep::default());
        loop {
            if stop.load(Ordering::Relaxed) { break; }
            let Ok(e) = tokio::time::timeout(Duration::from_millis(100), s.next()).await else { continue };
            match e {
                None => break,
                Some(Err(e)) => { if !stop.load(Ordering::Relaxed) { u.problem = Some(problem(&e, &choice)); } break }
                Some(Ok(Event::TextDelta { delta, .. })) if !delta.is_empty() => { st.first_at.get_or_insert_with(Instant::now); st.text += &delta; notify(json!({"t":"chunk","text":delta})); }
                Some(Ok(Event::ToolCall(c))) => { notify(json!({"t":"tool","name":c.name,"text":tools::describe(&c.name, &tools::fields(&choice, &c.name, c.arguments.clone()))})); st.calls.push(c); }
                Some(Ok(Event::ToolResult { result, preliminary: false })) => { let t = text(&result.output); notify(json!({"t":"tool_done","name":result.name,"outcome":t})); st.out.push((result.id, t)); }
                Some(Ok(Event::StepFinish(x))) => {
                    if let Some(t) = st.first_at.filter(|_| st.calls.is_empty()) { u.sec += t.elapsed().as_secs_f64(); u.tokens += x.usage.output_tokens; }
                    st.rounding(&mut u);
                }
                _ => {}
            }
        }
        if !st.text.is_empty() || !st.calls.is_empty() { st.rounding(&mut u); }
        u
    })))
}
/// Only the app itself can call Apple's built-in model. The engine stays in charge of the conversation, the tools and the approval.
fn apple(turn: &Arc<Mutex<Turn>>, choice: &Choice, system: &str, b: &[Value], conversation: i64, with_tools: bool) -> Result<Outcome, String> {
    static NR: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let nr = NR.fetch_add(1, Ordering::Relaxed) + 1;
    let (out, stop, rx) = { let mut b = turn.lock().unwrap(); (b.out.clone(), b.stop.clone(), b.apple.take().ok_or("apple")?) };
    let notify = |v: Value| { let _ = out.send(v); };
    // This small model reaches for tools too quickly; it only gets what fits the question.
    let t = if choice.bot.is_some() && with_tools { tools::without_preread(&tools::list(choice), choice.preread.is_some()) } else if with_tools { tools::fitting(&tools::list(choice), b) } else { json!([]) };
    notify(json!({"t":"apple","nr":nr,"system":system,"messages":b,"tools":t}));
    let (mut u, mut st, mut count, mut silent) = (Outcome::default(), SetupStep::default(), 0, Instant::now());
    loop {
        if stop.load(Ordering::Relaxed) { notify(json!({"t":"apple_stop"})); break; }
        if silent.elapsed() > Duration::from_secs(90) { notify(json!({"t":"apple_stop"})); u.problem = Some(l("Het model van Apple geeft geen antwoord. Probeer het opnieuw.", "Apple's model is not answering. Try again.")); break; }
        let v = match rx.recv_timeout(Duration::from_millis(100)) { Ok(v) if v["nr"] == nr => v, Ok(_) => continue, Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue, Err(_) => break };
        silent = Instant::now();
        match v["kind"].as_str().unwrap_or("") {
            "chunk" => {
                if !st.calls.is_empty() { st.rounding(&mut u); }
                let d = v["text"].as_str().unwrap_or(""); st.text += d; notify(json!({"t":"chunk","text":d}));
            }
            "tool" => {
                count += 1;
                let name = v["name"].as_str().unwrap_or("").to_string();
                let args = tools::fields(choice, &name, serde_json::from_str(v["args"].as_str().unwrap_or("")).unwrap_or(json!({})));
                let id = format!("a{nr}-{count}");
                notify(json!({"t":"tool","name":name,"text":tools::describe(&name, &args)}));
                // Only what was really offered to the model, and not endlessly.
                let allowed = count <= crate::max_rounds(choice) && t.as_array().is_some_and(|t| t.iter().any(|f| f["function"]["name"] == name.as_str()));
                let r = if allowed { tools::perform(&mut turn.lock().unwrap_or_else(|e| e.into_inner()), conversation, &name, &args) } else { l("Mislukt: dit kan nu niet.", "Failed: not possible now.") };
                let r: String = r.chars().take(6_000).collect();
                notify(json!({"t":"tool_done","name":name,"outcome":r}));
                st.calls.push(ToolCall { id: id.clone(), name: name, arguments: args, result_id: None }); st.out.push((id, r.clone()));
                notify(json!({"t":"apple_out","id":v["id"],"text":r}));
                silent = Instant::now();
            }
            "error" => { u.problem = Some(v["text"].as_str().unwrap_or("").to_string()); break; }
            _ => break,
        }
    }
    if !st.text.is_empty() || !st.calls.is_empty() { st.rounding(&mut u); }
    turn.lock().unwrap_or_else(|e| e.into_inner()).apple = Some(rx);
    Ok(u)
}
fn text(o: &ToolOutput) -> String { match serde_json::to_value(o) { Ok(Value::String(t)) => t, Ok(v) => v["text"].as_str().or(v["value"].as_str()).map(String::from).unwrap_or_else(|| v.to_string()), Err(_) => String::new() } }

/// Error in plain language; the key never appears in a message.
fn problem(e: &laravel::Error, k: &Choice) -> String {
    if e.is::<ai::InsufficientCredits>() { return l("Het tegoed bij je AI-aanbieder is op.", "Your AI provider account is out of credit."); }
    if e.is::<ai::RateLimited>() { return l("Je AI-aanbieder zegt: te veel verzoeken of je limiet is bereikt. Probeer het straks opnieuw.", "Your AI provider says: too many requests, or your limit is reached. Try again later."); }
    if e.is::<ai::Overloaded>() { return l("Je AI-aanbieder heeft het te druk. Probeer het zo opnieuw.", "Your AI provider is overloaded. Try again shortly."); }
    let status = e.downcast_ref::<ai::ProviderError>().and_then(|p| p.status);
    let t = e.to_string();
    let t = if k.key.len() > 6 { t.replace(&k.key, "•••") } else { t };
    match status {
        Some(401 | 403) => l("De sleutel wordt niet geaccepteerd. Controleer hem bij Instellingen > AI.", "The API key was rejected. Check it in Settings > AI."),
        Some(400) if t.to_lowercase().contains("api key") => l("De sleutel wordt niet geaccepteerd. Controleer hem bij Instellingen > AI.", "The API key was rejected. Check it in Settings > AI."),
        Some(404) => format!("{} {t}", l("Dit model bestaat niet bij je aanbieder.", "Your provider does not know this model.")),
        None if k.local() => format!("{} ({t})", l("Het model reageert niet goed.", "The model is not responding properly.")),
        None => format!("{} {t}", l("Geen verbinding met je AI-aanbieder.", "Could not reach your AI provider.")),
        _ => t,
    }
}
