//! /data/openmcm2/game.conf: the title's few settings, all optional.
// SPDX-License-Identifier: GPL-3.0-or-later

use std::net::SocketAddrV4;
use std::path::PathBuf;

#[derive(Debug, Clone, PartialEq)]
pub struct Config {
    /// Where the log goes over UDP as well (a computer running tools/logrecv.py): only when
    /// game.conf names a `log_host`. The log file is always written.
    pub log: Option<SocketAddrV4>,
    /// The game's files, instead of looking in the usual places.
    pub game_dir: Option<PathBuf>,
    /// More of mm2-viewer's options, after the game folder.
    pub args: Vec<String>,
}

impl Config {
    /// The settings in `text`, and the lines that were not understood.
    pub fn parse(text: &str) -> (Config, Vec<String>) {
        let mut c = Config {
            log: None,
            game_dir: None,
            args: Vec::new(),
        };
        let mut problems = Vec::new();
        let (mut host, mut port) = (None, mm2_ps5_sys::DEFAULT_LOG_PORT);
        for line in text.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
            let Some((k, v)) = line.split_once('=') else {
                problems.push(format!("not key=value: {line}"));
                continue;
            };
            let (k, v) = (k.trim(), v.trim());
            let ok = match k {
                "log_host" => v.parse().map(|ip| host = Some(ip)).is_ok(),
                "log_port" => v.parse().map(|p| port = p).is_ok(),
                "game_dir" => {
                    c.game_dir = Some(PathBuf::from(v));
                    true
                }
                "args" => {
                    c.args = v.split_whitespace().map(String::from).collect();
                    true
                }
                _ => false,
            };
            if !ok {
                problems.push(format!("ignored: {line}"));
            }
        }
        c.log = host.map(|ip| SocketAddrV4::new(ip, port));
        (c, problems)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_and_overrides() {
        let (c, p) = Config::parse("");
        assert_eq!(c.log, None, "no UDP log unless asked for");
        assert!(p.is_empty() && c.game_dir.is_none() && c.args.is_empty());
        let (c, p) = Config::parse("# x\nlog_host=10.0.0.5\ngame_dir = /mnt/usb0/MCM2\nargs= --enhanced  --laps 5\nbogus=1\nnokey\nlog_port=x\n");
        assert_eq!(c.log.unwrap().to_string(), "10.0.0.5:9930");
        assert_eq!(c.game_dir, Some(PathBuf::from("/mnt/usb0/MCM2")));
        assert_eq!(c.args, ["--enhanced", "--laps", "5"]);
        assert_eq!(p.len(), 3);
        let (c, _) = Config::parse("log_port=9999\n");
        assert_eq!(c.log, None, "a port alone turns nothing on");
        let (c, _) = Config::parse("log_port=9999\nlog_host=10.0.0.5\n");
        assert_eq!(c.log.unwrap().to_string(), "10.0.0.5:9999");
    }
}
