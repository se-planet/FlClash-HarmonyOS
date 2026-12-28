//! Local fixture for V2 Q05. No Resolver, sockets, UI process or real user data.
use super::*;
use concord_common::{ConnEnd, DnsRecord, EndReason, Initiator};
use std::thread::sleep;

#[derive(Default)]
struct Memory {
    rss: Vec<u64>,
    missing: usize,
}

impl Memory {
    fn take(&mut self) {
        let rss = concord_platform::resident_memory();
        if rss == 0 {
            self.missing += 1;
        } else {
            self.rss.push(rss);
        }
    }
    fn report(mut self) -> Value {
        self.rss.sort_unstable();
        json!({"samples":self.rss.len(),"missing":self.missing,
            "median":self.rss.get(self.rss.len()/2),"peak":self.rss.last()})
    }
}

fn idle(seconds: usize) -> Value {
    let mut memory = Memory::default();
    let start = Instant::now();
    for n in 1..=seconds {
        sleep(Duration::from_secs(n as u64).saturating_sub(start.elapsed()));
        memory.take();
    }
    memory.report()
}

struct Fixture {
    events: Arc<Events>,
    runtime: Runtime,
    args: Value,
    active: VecDeque<Arc<ConnRecord>>,
    history: VecDeque<u64>,
    opened: usize,
    closed: usize,
    dns: u64,
    pages: usize,
    peak_page: usize,
    peak_active_bytes: usize,
    peak_history_bytes: usize,
    peak_pin_bytes: usize,
}

impl Fixture {
    fn new() -> Self {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        let events = Events::new(EventBus::new());
        let args = json!({"details":true,"detailToken":"f".repeat(32)});
        let mut fixture = Self {
            events,
            runtime,
            args,
            active: VecDeque::with_capacity(MAX_TRACKED),
            history: VecDeque::with_capacity(HISTORY),
            opened: 0,
            closed: 0,
            dns: 0,
            pages: 0,
            peak_page: 0,
            peak_active_bytes: 0,
            peak_history_bytes: 0,
            peak_pin_bytes: 0,
        };
        fixture
            .events
            .authorize(&fixture.args, &fixture.runtime)
            .unwrap();
        for _ in 0..MAX_TRACKED {
            fixture.open();
        }
        fixture.snapshot(true);
        fixture
    }

    fn open(&mut self) {
        let row = Arc::new(sample());
        self.events.publish(CoreEvent::Request(row.clone()));
        self.active.push_front(row);
        self.opened += 1;
    }

    fn produce(&mut self, n: usize) {
        assert!(!self.events.wants_dns());
        for _ in 0..n {
            let old = self.active.pop_back().unwrap();
            old.set_end(ConnEnd::new(EndReason::Finished));
            self.events.closed(&old);
            self.closed += 1;
            if self.history.len() == HISTORY {
                self.history.pop_back();
            }
            self.history.push_front(old.seq);
            self.open();
        }
        // Exercise even unsolicited DNS events. Observation must not request or retain them.
        for _ in 0..5 * n {
            self.dns += 1;
            self.events.publish(CoreEvent::Dns(DnsRecord {
                id: self.dns,
                domain: "fixture.invalid".to_owned(),
                qtype: "A".to_owned(),
                initiator: Initiator::App,
                upstream: String::new(),
                cached: false,
                answers: vec!["192.0.2.1".to_owned()],
                rcode: "NOERROR".to_owned(),
                error: String::new(),
                delay_ms: 0,
                time: SystemTime::now(),
            }));
        }
        let state = self.events.capture.lock().unwrap();
        assert_eq!(state.tracked(), MAX_TRACKED);
        assert_eq!(state.history.len(), self.history.len());
        assert_eq!(state.omitted + self.history.len(), self.closed);
        assert!(
            state.active_bytes <= ACTIVE_BYTES
                && state.history_bytes <= HISTORY_BYTES
                && state.baseline.closed_bytes <= HISTORY_BYTES
        );
        self.peak_active_bytes = self.peak_active_bytes.max(state.active_bytes);
        self.peak_history_bytes = self.peak_history_bytes.max(state.history_bytes);
        self.peak_pin_bytes = self.peak_pin_bytes.max(state.baseline.closed_bytes);
    }

    fn snapshot(&mut self, all: bool) {
        let mut version = 0;
        let mut offset = 0;
        loop {
            self.args["offset"] = json!(offset);
            self.args["pageVersion"] = json!(version);
            let mut view = json!({"version":1,"count":self.active.len(),"rss":0,"tx":0,"rx":0,"up":0,"down":0});
            self.events
                .observe(&self.args, &mut view, &self.runtime)
                .unwrap();
            if offset == 0 {
                version = view["pageVersion"].as_u64().unwrap();
            }
            assert!(version > 0);
            assert_eq!(view["pageVersion"], version);
            assert_eq!(view["tracked"], MAX_TRACKED);
            assert_eq!(view["historyCount"], self.history.len());
            assert_eq!(view["omitted"], self.closed - self.history.len());
            assert_eq!(
                view["gap"],
                if self.closed > self.history.len() {
                    "size"
                } else {
                    ""
                }
            );
            let previous = offset;
            for field in ["flows", "history"] {
                for row in view[field].as_array().unwrap() {
                    let wanted = if offset < MAX_TRACKED {
                        assert_eq!(field, "flows");
                        self.active[offset].seq
                    } else {
                        assert_eq!(field, "history");
                        self.history[offset - MAX_TRACKED]
                    };
                    assert_eq!(row["id"], wanted.to_string());
                    offset += 1;
                }
            }
            assert!((1..=100).contains(&(offset - previous)));
            self.pages += 1;
            let next = view["nextOffset"].as_u64();
            self.peak_page = self.peak_page.max(bridge_budget::page_size(view).unwrap());
            if !all {
                break;
            }
            if let Some(next) = next {
                assert_eq!(next as usize, offset);
            } else {
                assert_eq!(offset, self.active.len() + self.history.len());
                break;
            }
        }
    }

    fn stop(self) -> Value {
        self.events
            .authorize(&json!({"details":false}), &self.runtime)
            .unwrap();
        assert!(!self.events.enabled());
        let state = self.events.capture.lock().unwrap();
        assert!(state.active.is_empty() && state.history.is_empty() && state.token.is_empty());
        assert!(state.baseline.history.is_empty() && state.baseline.closed.is_empty());
        assert_eq!(self.opened - self.closed, self.active.len());
        json!({"initial":MAX_TRACKED,"openedAfterInitial":self.opened-MAX_TRACKED,
            "closed":self.closed,"finalActive":self.active.len(),"historyKept":self.history.len(),
            "historyEvicted":self.closed-self.history.len(),"dnsOfferedButNotSubscribed":self.dns,
            "pages":self.pages,"peakPageEncoded":self.peak_page,
            "peakActiveCharge":self.peak_active_bytes,"peakHistoryCharge":self.peak_history_bytes,
            "peakPinnedClosureCharge":self.peak_pin_bytes,"captureEmptyAfterRevoke":true})
    }
}

#[test]
fn synthetic_churn_crosses_the_pin_window_and_recovers() {
    let mut fixture = Fixture::new();
    for n in [10, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 10] {
        fixture.produce(n);
    }
    fixture.snapshot(true);
    fixture.produce(10);
    fixture.snapshot(true);
    let report = fixture.stop();
    assert_eq!(report["closed"], 530);
    assert_eq!(report["dnsOfferedButNotSubscribed"], 2650);
}

#[test]
#[ignore = "Q05 sustained wall-clock replay, 790 seconds including idle windows"]
fn sustained_q05() {
    replay(600, 10, 60);
}

#[test]
#[ignore = "20 minute offline event and memory soak"]
fn sustained_twenty_minutes() {
    replay(960, 30, 90);
}

fn replay(steady: usize, burst: usize, recovery: usize) {
    let baseline = idle(60);
    println!("S0_IDLE {baseline}");
    let mut fixture = Fixture::new();
    let mut overruns = 0;
    let mut cadence = 0;
    let mut windows = Vec::new();
    let start = Instant::now();
    for (name, seconds, rate) in [
        ("steady", steady, 100),
        ("burst", burst, 500),
        ("recovery", recovery, 100),
    ] {
        let mut memory = Memory::default();
        let mut times = Vec::new();
        for second in 1..=seconds {
            for _ in 0..10 {
                cadence += 1;
                let due = Duration::from_millis(100 * cadence);
                sleep(due.saturating_sub(start.elapsed()));
                if start.elapsed().saturating_sub(due) >= Duration::from_millis(100) {
                    overruns += 1;
                }
                fixture.produce(rate / 10);
                if name == "burst" {
                    memory.take();
                }
            }
            let sample = Instant::now();
            fixture.snapshot(second % 10 == 0);
            times.push(sample.elapsed().as_micros());
            if name != "burst" {
                memory.take();
            }
        }
        times.sort_unstable();
        let result = json!({"phase":name,"seconds":seconds,"pairsPerSecond":rate,
            "maxReadMicros":times.last(),"hostRss":memory.report(),"windows":times.len()});
        println!("S0_LOAD {result}");
        windows.push(result);
    }
    let counters = fixture.stop();
    let pairs = (steady + recovery) * 100 + burst * 500;
    assert_eq!(counters["openedAfterInitial"], pairs);
    assert_eq!(counters["closed"], pairs);
    assert_eq!(counters["dnsOfferedButNotSubscribed"], pairs * 5);
    let elapsed = start.elapsed().as_millis();
    let released = idle(60);
    let summary = json!({"baselineRss":baseline,"phases":windows,"counters":counters,
        "elapsedLoadMs":elapsed,"late100msTicks":overruns,"releasedRss":released,
        "hostOnly":true,"pssMeasured":false,"uiMeasured":false});
    println!("S0_Q05 {summary}");
}
