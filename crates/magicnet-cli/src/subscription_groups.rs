use std::collections::{HashMap, HashSet};
use std::path::Path;

use serde_json::{json, Value};
use serde_yaml_ng::Value as Yaml;

use crate::subscriptions::{validate_subscription_url, SubscriptionSourceGuard};
use crate::utils::{read_module_text_bounded, write_text_file};
use crate::App;

pub(crate) const SETTING: &str = ".config/sing-box/subscription.preserve-groups";
const MAX_SOURCE: u64 = 8 * 1024 * 1024;
const MAX_OUTBOUNDS: u64 = 32 * 1024 * 1024;
const MAX_GROUPS: usize = 128;
const MAX_MEMBERS: usize = 4096;

pub(crate) fn configured(app: &App) -> Result<bool, String> {
    match read_module_text_bounded(app, Path::new(SETTING), 4)?.as_deref() {
        None | Some("" | "off\n") => Ok(false),
        Some("on\n") => Ok(true),
        _ => Err("Invalid subscription group setting".into()),
    }
}

pub(crate) fn set(app: &App, args: &[String]) -> Result<(), String> {
    match args {
        [action, value] if action == "set" && matches!(value.as_str(), "on" | "off") => {
            let _guard = SubscriptionSourceGuard::acquire(app)?;
            write_text_file(app, Path::new(SETTING), &format!("{value}\n"))
        }
        _ => Err("Usage: cli sub groups set on|off".into()),
    }
}

pub(crate) fn merge_files(app: &App, args: &[String]) -> Result<(), String> {
    let [source, outbounds] = args else {
        return Err("Expected subscription source and generated outbounds paths".into());
    };
    let read = |name: &str, limit| -> Result<String, String> {
        let relative = Path::new(name)
            .strip_prefix(&app.moddir)
            .map_err(|_| "Expected a path below the module directory")?;
        read_module_text_bounded(app, relative, limit)?.ok_or_else(|| "Missing import input".into())
    };
    let source = read(source, MAX_SOURCE)?;
    let outbounds = read(outbounds, MAX_OUTBOUNDS)?;
    let mut outbounds: Vec<Value> =
        serde_json::from_str(&outbounds).map_err(|_| "Invalid generated subscription outbounds")?;
    merge(&source, &mut outbounds)?;
    println!("{}", Value::Array(outbounds));
    Ok(())
}

struct Group<'a> {
    name: &'a str,
    members: Vec<&'a str>,
    outbound: Value,
}

fn name(value: &Yaml) -> Result<&str, &'static str> {
    value
        .as_str()
        .filter(|name| {
            !name.trim().is_empty()
                && name.encode_utf16().count() <= 240
                && !name.chars().any(char::is_control)
        })
        .ok_or("Invalid subscription group name or member")
}

fn parse_group(value: &Yaml) -> Result<Group<'_>, &'static str> {
    let fields = value.as_mapping().ok_or("Invalid subscription group")?;
    let kind = value["type"]
        .as_str()
        .ok_or("Invalid subscription group type")?;
    let allowed = ["name", "type", "proxies"];
    let testing = ["url", "interval", "tolerance", "lazy"];
    if !matches!(kind, "select" | "url-test")
        || !fields.keys().all(|key| {
            key.as_str().is_some_and(|key| {
                allowed.contains(&key) || (kind == "url-test" && testing.contains(&key))
            })
        })
    {
        return Err("Unsupported subscription group type or option");
    }
    let group_name = name(&value["name"])?;
    if group_name.encode_utf16().count() > 180
        || matches!(
            group_name,
            "DIRECT"
                | "REJECT"
                | "REJECT-DROP"
                | "warp"
                | "chain"
                | "chain-auto"
                | "chain-hop1"
                | "chain-exit"
        )
        || group_name.starts_with("magicnet-chain-")
    {
        return Err("Reserved or oversized subscription group name");
    }
    let entries = value["proxies"]
        .as_sequence()
        .filter(|entries| !entries.is_empty() && entries.len() <= MAX_MEMBERS)
        .ok_or("Expected a nonempty explicit subscription group member list")?;
    let members = entries.iter().map(name).collect::<Result<Vec<_>, _>>()?;
    let mapped = members.iter().map(|member| match *member {
        "DIRECT" => "direct",
        "REJECT" => "block",
        member => member,
    });
    let mut outbound = json!({
        "tag": group_name,
        "type": if kind == "select" { "selector" } else { "urltest" },
        "outbounds": mapped.collect::<Vec<_>>(),
    });
    if kind == "url-test" {
        if let Some(url) = value.get("url") {
            let url = url.as_str().ok_or("Invalid subscription group test URL")?;
            let validation_url = url
                .strip_prefix("http://")
                .map(|suffix| format!("https://{suffix}"));
            validate_subscription_url(validation_url.as_deref().unwrap_or(url))
                .map_err(|_| "Invalid subscription group test URL")?;
            outbound["url"] = json!(url);
        }
        if let Some(interval) = value.get("interval") {
            let seconds = interval
                .as_u64()
                .filter(|seconds| *seconds > 0)
                .ok_or("Invalid subscription group test interval")?;
            outbound["interval"] = json!(format!("{seconds}s"));
        }
        if let Some(tolerance) = value.get("tolerance") {
            let tolerance = tolerance
                .as_u64()
                .and_then(|ms| u16::try_from(ms).ok())
                .ok_or("Invalid subscription group test tolerance")?;
            outbound["tolerance"] = json!(tolerance);
        }
        if let Some(lazy) = value.get("lazy") {
            outbound["lazy_start"] = json!(lazy
                .as_bool()
                .ok_or("Invalid subscription group lazy flag")?);
        }
    }
    Ok(Group {
        name: group_name,
        members,
        outbound,
    })
}

fn check_cycles(
    index: usize,
    groups: &[Group<'_>],
    indices: &HashMap<&str, usize>,
    visiting: &mut HashSet<usize>,
    checked: &mut HashSet<usize>,
) -> Result<(), &'static str> {
    if checked.contains(&index) {
        return Ok(());
    }
    if !visiting.insert(index) {
        return Err("Subscription groups contain a cycle");
    }
    for member in &groups[index].members {
        if let Some(&child) = indices.get(member) {
            check_cycles(child, groups, indices, visiting, checked)?;
        }
    }
    visiting.remove(&index);
    checked.insert(index);
    Ok(())
}

fn merge(source: &str, outbounds: &mut Vec<Value>) -> Result<(), &'static str> {
    let mut document: Yaml =
        serde_yaml_ng::from_str(source).map_err(|_| "Invalid Clash/Mihomo YAML")?;
    document
        .apply_merge()
        .map_err(|_| "Invalid Clash/Mihomo YAML merge key")?;
    let Some(entries) = document.get("proxy-groups") else {
        return Ok(());
    };
    let entries = entries
        .as_sequence()
        .filter(|entries| entries.len() <= MAX_GROUPS)
        .ok_or("Invalid or oversized subscription group list")?;
    if entries.is_empty() {
        return Ok(());
    }
    let member_count = entries
        .iter()
        .filter_map(|group| group["proxies"].as_sequence())
        .map(Vec::len)
        .sum::<usize>();
    if member_count > MAX_MEMBERS {
        return Err("Oversized subscription group member lists");
    }
    let groups = entries
        .iter()
        .map(parse_group)
        .collect::<Result<Vec<_>, _>>()?;
    let mut indices = HashMap::new();
    let existing: HashMap<_, _> = outbounds
        .iter()
        .filter_map(|outbound| Some((outbound["tag"].as_str()?, outbound)))
        .collect();
    for (index, group) in groups.iter().enumerate() {
        if existing.contains_key(group.name) || indices.insert(group.name, index).is_some() {
            return Err("Subscription group name conflicts with an existing outbound");
        }
    }
    for group in &groups {
        for member in &group.members {
            if !matches!(*member, "DIRECT" | "REJECT")
                && !indices.contains_key(member)
                && !existing
                    .get(member)
                    .is_some_and(|node| node["server"].is_string())
            {
                return Err("Subscription group references a missing or filtered member");
            }
        }
    }
    let mut visiting = HashSet::new();
    let mut checked = HashSet::new();
    for index in 0..groups.len() {
        check_cycles(index, &groups, &indices, &mut visiting, &mut checked)?;
    }
    let proxy = outbounds
        .iter_mut()
        .find(|outbound| outbound["tag"] == "proxy")
        .and_then(|proxy| proxy["outbounds"].as_array_mut())
        .ok_or("Missing generated proxy selector")?;
    proxy.splice(0..0, groups.iter().map(|group| json!(group.name)));
    outbounds.extend(groups.into_iter().map(|group| group.outbound));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn generated() -> Vec<Value> {
        vec![
            json!({"tag":"proxy","type":"selector","outbounds":["节点","direct"],"default":"节点"}),
            json!({"tag":"节点","type":"trojan","server":"node.example.invalid"}),
            json!({"tag":"direct","type":"direct"}),
            json!({"tag":"block","type":"block"}),
        ]
    }

    #[test]
    fn imports_nested_groups_and_keeps_the_primary_default() {
        let mut output = generated();
        merge(
            r#"
default-group: &common
  type: select
proxy-groups:
  - <<: *common
    name: 手动选择
    proxies: [自动测速, 节点, DIRECT, REJECT]
  - {name: 自动测速, type: url-test, proxies: [节点], url: "http://example.invalid/204", interval: 30, tolerance: 10}
rules:
  - MATCH,DIRECT
"#,
            &mut output,
        )
        .unwrap();
        assert_eq!(output[0]["default"], "节点");
        assert_eq!(
            output[0]["outbounds"],
            json!(["手动选择", "自动测速", "节点", "direct"])
        );
        assert_eq!(
            output[4]["outbounds"],
            json!(["自动测速", "节点", "direct", "block"])
        );
        assert_eq!(
            output[5],
            json!({"tag":"自动测速","type":"urltest","outbounds":["节点"],
                "url":"http://example.invalid/204","interval":"30s","tolerance":10})
        );
    }

    #[test]
    fn validates_every_group_before_modifying_output() {
        for entries in [
            "{name: A, type: select, proxies: [A]}",
            "{name: proxy, type: select, proxies: [节点]}",
            "{name: A, type: select, proxies: [missing]}",
            "{name: A, type: fallback, proxies: [节点]}",
            "{name: A, type: select, proxies: [节点], use: [provider]}",
            "{name: A, type: url-test, proxies: [节点], url: 'https://127.0.0.1/'}",
            "{name: A, type: select, proxies: [B]}, {name: B, type: select, proxies: [A]}",
            "{name: A, type: select, proxies: [节点]}, {name: A, type: select, proxies: [节点]}",
        ] {
            let mut output = generated();
            assert!(
                merge(&format!("proxy-groups: [{entries}]"), &mut output).is_err(),
                "{entries}"
            );
            assert_eq!(output, generated());
        }
    }

    #[test]
    fn leaves_a_node_only_subscription_alone() {
        let mut output = generated();
        merge("metadata: {proxy-groups: []}\nproxies: []", &mut output).unwrap();
        assert_eq!(output, generated());
    }
}
