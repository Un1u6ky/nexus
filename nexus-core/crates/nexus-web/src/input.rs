use serde_json::{json, Map, Value};

/// The largest JSON message a browser may send as remote input.
pub const MAX_INPUT_MESSAGE: usize = 4096;
/// How many input messages one session may send per second.
pub const INPUT_PER_SECOND: u32 = 300;

/// Validates and normalizes one browser input message for the desktop app.
/// Coordinates are clamped to 0..1; unknown fields are dropped; invalid shapes return `None`.
pub fn validate_input(text: &str) -> Option<String> {
    if text.is_empty() || text.len() > MAX_INPUT_MESSAGE {
        return None;
    }
    let value: Value = serde_json::from_str(text).ok()?;
    let object = value.as_object()?;
    let kind = object.get("kind")?.as_str()?;
    match kind {
        "control" => {
            let action = object.get("action")?.as_str()?;
            match action {
                "start" | "stop" | "release" => Some(json!({"kind": "control", "action": action}).to_string()),
                _ => None,
            }
        }
        "pointer" => {
            let action = object.get("action")?.as_str()?;
            if !matches!(action, "move" | "button" | "wheel") {
                return None;
            }
            let mut out = Map::new();
            out.insert("kind".into(), json!("pointer"));
            out.insert("action".into(), json!(action));
            if object.contains_key("x") || object.contains_key("y") || action == "move" {
                let x = coordinate(object.get("x"))?;
                let y = coordinate(object.get("y"))?;
                out.insert("x".into(), json!(x));
                out.insert("y".into(), json!(y));
            }
            if let Some(button) = object.get("button") {
                let number = button.as_u64()?;
                if number > 4 {
                    return None;
                }
                out.insert("button".into(), json!(number));
            }
            if let Some(pressed) = object.get("pressed") {
                out.insert("pressed".into(), json!(pressed.as_bool()?));
            }
            if let Some(delta) = object.get("delta") {
                let number = delta.as_f64()?;
                if !number.is_finite() {
                    return None;
                }
                out.insert("delta".into(), json!(number.clamp(-10_000.0, 10_000.0)));
            }
            if let Some(delta_x) = object.get("deltaX") {
                let number = delta_x.as_f64()?;
                if !number.is_finite() {
                    return None;
                }
                out.insert("deltaX".into(), json!(number.clamp(-10_000.0, 10_000.0)));
            }
            if let Some(list) = object.get("modifiers") {
                out.insert("modifiers".into(), json!(modifiers(list)?));
            }
            Some(Value::Object(out).to_string())
        }
        "key" => {
            let action = object.get("action")?.as_str()?;
            if !matches!(action, "down" | "up" | "text") {
                return None;
            }
            let mut out = Map::new();
            out.insert("kind".into(), json!("key"));
            out.insert("action".into(), json!(action));
            for (name, limit) in [("code", 32usize), ("key", 32), ("text", 256)] {
                if let Some(value) = object.get(name) {
                    let text = value.as_str()?;
                    if text.chars().count() > limit || text.chars().any(char::is_control) {
                        return None;
                    }
                    out.insert(name.into(), json!(text));
                }
            }
            if action == "text" && !out.contains_key("text") {
                return None;
            }
            if let Some(list) = object.get("modifiers") {
                out.insert("modifiers".into(), json!(modifiers(list)?));
            }
            Some(Value::Object(out).to_string())
        }
        _ => None,
    }
}

fn coordinate(value: Option<&Value>) -> Option<f64> {
    let number = value?.as_f64()?;
    if !number.is_finite() {
        return None;
    }
    Some(number.clamp(0.0, 1.0))
}

fn modifiers(value: &Value) -> Option<Vec<String>> {
    let list = value.as_array()?;
    if list.len() > 8 {
        return None;
    }
    let mut out = Vec::new();
    for item in list {
        let name = item.as_str()?;
        if name.is_empty() || name.len() > 16 || !name.chars().all(|character| character.is_ascii_alphabetic()) {
            return None;
        }
        let lower = name.to_ascii_lowercase();
        if matches!(lower.as_str(), "shift" | "control" | "ctrl" | "alt" | "option" | "cmd" | "meta" | "caps" | "capslock") {
            out.push(lower);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pointer_coordinates_are_clamped_and_normalized() {
        let text = validate_input(r#"{"kind":"pointer","action":"move","x":-2,"y":1.7,"extra":"drop"}"#).unwrap();
        let value: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(value["x"], 0.0);
        assert_eq!(value["y"], 1.0);
        assert!(value.get("extra").is_none());
        let button = validate_input(r#"{"kind":"pointer","action":"button","x":0.42,"y":0.31,"button":0,"pressed":true}"#).unwrap();
        assert!(button.contains("\"pressed\":true"));
        assert!(validate_input(r#"{"kind":"pointer","action":"button","button":9,"pressed":true}"#).is_none());
        assert!(validate_input(r#"{"kind":"pointer","action":"wheel","delta":-3}"#).is_some());
        assert!(validate_input(r#"{"kind":"pointer","action":"wheel","delta":-3,"deltaX":2.5}"#).unwrap().contains("\"deltaX\":2.5"));
    }

    #[test]
    fn key_and_control_shapes() {
        let text = validate_input(r#"{"kind":"key","action":"text","text":"я","modifiers":["cmd"]}"#).unwrap();
        assert!(text.contains("\"text\":\"я\""));
        assert!(validate_input(r#"{"kind":"key","action":"down","code":"KeyA","key":"a","modifiers":["shift"]}"#).is_some());
        assert!(validate_input(r#"{"kind":"key","action":"text"}"#).is_none());
        assert!(validate_input(r#"{"kind":"control","action":"start"}"#).is_some());
        assert!(validate_input(r#"{"kind":"control","action":"reboot"}"#).is_none());
        assert!(validate_input(r#"{"kind":"exec","action":"open"}"#).is_none());
        assert!(validate_input(&"x".repeat(MAX_INPUT_MESSAGE + 1)).is_none());
    }
}
