//! In-process latency stats, served at GET /api/metrics. Cheap enough to leave on: one mutex
//! push per request, percentiles computed only when someone asks.

use serde_json::{Value, json};
use std::collections::{BTreeMap, VecDeque};
use std::sync::Mutex;
use std::time::Instant;

/// Most recent samples kept per series for percentiles.
const WINDOW: usize = 1024;

#[derive(Default)]
struct Series {
    count: u64,
    errors: u64,
    total_ms: f64,
    max_ms: f64,
    bytes: u64,
    recent: VecDeque<f64>,
}

pub struct Metrics {
    started: Instant,
    series: Mutex<BTreeMap<String, Series>>,
}

impl Metrics {
    pub fn new() -> Self {
        Self { started: Instant::now(), series: Mutex::new(BTreeMap::new()) }
    }

    /// Record one sample of `name` (e.g. "GET /api/files", "llm anthropic ttfb").
    pub fn record(&self, name: &str, ms: f64, error: bool, bytes: u64) {
        let mut all = self.series.lock().unwrap();
        let s = all.entry(name.to_owned()).or_default();
        s.count += 1;
        s.errors += error as u64;
        s.total_ms += ms;
        s.max_ms = s.max_ms.max(ms);
        s.bytes += bytes;
        if s.recent.len() == WINDOW {
            s.recent.pop_front();
        }
        s.recent.push_back(ms);
    }

    pub fn snapshot(&self) -> Value {
        let all = self.series.lock().unwrap();
        let series: serde_json::Map<String, Value> = all
            .iter()
            .map(|(name, s)| {
                let mut sorted: Vec<f64> = s.recent.iter().copied().collect();
                sorted.sort_by(f64::total_cmp);
                let pct = |p: f64| sorted.get(((sorted.len() as f64 - 1.0) * p).round() as usize).copied().unwrap_or(0.0);
                let round = |x: f64| (x * 100.0).round() / 100.0;
                let mut v = json!({
                    "count": s.count,
                    "errors": s.errors,
                    "mean_ms": round(s.total_ms / s.count.max(1) as f64),
                    "p50_ms": round(pct(0.5)),
                    "p95_ms": round(pct(0.95)),
                    "max_ms": round(s.max_ms),
                });
                if s.bytes > 0 {
                    v["bytes"] = json!(s.bytes);
                }
                (name.clone(), v)
            })
            .collect();
        json!({ "uptime_s": self.started.elapsed().as_secs(), "series": series })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn percentiles_and_window() {
        let m = Metrics::new();
        for i in 1..=100 {
            m.record("x", i as f64, i % 10 == 0, 1);
        }
        let s = &m.snapshot()["series"]["x"];
        assert_eq!(s["count"], 100);
        assert_eq!(s["errors"], 10);
        assert_eq!(s["p50_ms"], 51.0);
        assert_eq!(s["p95_ms"], 95.0);
        assert_eq!(s["max_ms"], 100.0);
        for _ in 0..WINDOW {
            m.record("x", 1.0, false, 0);
        }
        assert_eq!(m.snapshot()["series"]["x"]["p95_ms"], 1.0); // old samples aged out
    }
}
