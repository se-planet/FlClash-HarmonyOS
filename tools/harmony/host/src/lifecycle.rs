use std::os::fd::OwnedFd;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, mpsc};
use std::thread;

type Result<T> = std::result::Result<T, &'static str>;

pub trait Owner: Send + 'static {
    fn drain(&mut self) -> bool;
}

#[derive(Default)]
pub struct Stop {
    sealed: AtomicBool,
    wake: Mutex<Option<mpsc::SyncSender<Vec<u8>>>>,
}

impl Stop {
    pub fn bind(&self, tx: mpsc::SyncSender<Vec<u8>>) -> Result<()> {
        *self.wake.lock().map_err(|_| "lock")? = Some(tx);
        self.check()
    }

    pub fn check(&self) -> Result<()> {
        if self.sealed.load(Ordering::Acquire) {
            Err("expired")
        } else {
            Ok(())
        }
    }

    fn cancel(&self) {
        self.sealed.store(true, Ordering::Release);
        if let Ok(wake) = self.wake.lock()
            && let Some(tx) = wake.as_ref()
        {
            let _ = tx.try_send(Vec::new());
        }
    }
}

pub const FAILED: i32 = -2;
pub const UNKNOWN: i32 = -1;
pub const DRAINING: i32 = 0;
pub const RELEASED: i32 = 1;
pub const RESERVED: i32 = 2;
pub const BUSY: i32 = 3;
pub const READY: i32 = 4;
pub const COPIED: i32 = 5;
const REJECTED: i32 = 6;

struct Entry<T> {
    epoch: String,
    owner: Option<T>,
    stop: Arc<Stop>,
    phase: i32,
    busy: bool,
    copied: bool,
    staged: Option<OwnedFd>,
}

pub struct Gate<T> {
    entry: Mutex<Option<Entry<T>>>,
    returned: Condvar,
}

pub struct Lease<'a, T> {
    gate: &'a Gate<T>,
    pub owner: Option<T>,
    pub stop: Arc<Stop>,
    pub staged: Option<OwnedFd>,
    pub initialized: bool,
}

impl<T> Drop for Lease<'_, T> {
    fn drop(&mut self) {
        drop(self.staged.take());
        if let Ok(mut guard) = self.gate.entry.lock()
            && let Some(slot) = guard.as_mut()
        {
            slot.owner = self.owner.take();
            slot.busy = false;
            if !matches!(slot.phase, DRAINING | FAILED) {
                slot.phase = if thread::panicking() || !self.initialized || slot.owner.is_none() {
                    REJECTED
                } else if slot.staged.is_some() {
                    COPIED
                } else {
                    READY
                };
            }
            self.gate.returned.notify_all();
        }
    }
}

impl<T: Owner> Gate<T> {
    pub const fn new() -> Self {
        Self {
            entry: Mutex::new(None),
            returned: Condvar::new(),
        }
    }

    pub fn occupied(&self) -> Result<bool> {
        Ok(self
            .entry
            .lock()
            .map_err(|_| "lock")?
            .as_ref()
            .is_some_and(|e| e.phase != RELEASED))
    }

    pub fn reserve(&self, epoch: &str) -> Result<()> {
        let mut guard = self.entry.lock().map_err(|_| "lock")?;
        if epoch.is_empty()
            || guard
                .as_ref()
                .is_some_and(|e| e.phase != RELEASED || e.epoch == epoch)
        {
            return Err("guard");
        }
        *guard = Some(Entry {
            epoch: epoch.to_owned(),
            owner: None,
            stop: Arc::new(Stop::default()),
            phase: RESERVED,
            busy: false,
            copied: false,
            staged: None,
        });
        Ok(())
    }

    pub fn stage(&self, epoch: &str, copy: impl FnOnce() -> Result<OwnedFd>) -> Result<()> {
        let mut guard = self.entry.lock().map_err(|_| "lock")?;
        let slot = guard
            .as_mut()
            .filter(|e| e.epoch == epoch && e.phase == READY && !e.copied)
            .ok_or("expired")?;
        slot.staged = Some(copy()?);
        slot.copied = true;
        slot.phase = COPIED;
        Ok(())
    }

    pub fn lease(&self, epoch: &str, opening: bool, attach: bool) -> Result<Lease<'_, T>> {
        let mut guard = self.entry.lock().map_err(|_| "lock")?;
        let slot = guard
            .as_mut()
            .filter(|e| e.epoch == epoch)
            .ok_or("expired")?;
        let expected = if opening {
            RESERVED
        } else if attach {
            COPIED
        } else {
            READY
        };
        if slot.phase != expected {
            return Err(if slot.phase == BUSY {
                "busy"
            } else {
                "expired"
            });
        }
        slot.phase = BUSY;
        slot.busy = true;
        Ok(Lease {
            gate: self,
            owner: slot.owner.take(),
            stop: slot.stop.clone(),
            staged: slot.staged.take(),
            initialized: !opening,
        })
    }

    pub fn state(&self, epoch: &str) -> i32 {
        let Ok(guard) = self.entry.lock() else {
            return FAILED;
        };
        guard
            .as_ref()
            .filter(|e| e.epoch == epoch)
            .map_or(UNKNOWN, |e| e.phase)
    }

    pub fn stop(&'static self, epoch: &str) -> i32 {
        let Ok(mut guard) = self.entry.lock() else {
            return FAILED;
        };
        let Some(slot) = guard.as_mut().filter(|e| e.epoch == epoch) else {
            return UNKNOWN;
        };
        if matches!(slot.phase, DRAINING | RELEASED | FAILED) {
            return slot.phase;
        }
        slot.phase = DRAINING;
        slot.stop.cancel();
        drop(slot.staged.take());
        drop(guard);
        let started = thread::Builder::new()
            .name("flow-drain".into())
            .spawn(move || {
                let result =
                    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| self.drain()));
                self.finish(result.is_ok_and(|ok| ok));
            });
        if started.is_err() {
            self.finish(false);
            return FAILED;
        }
        DRAINING
    }

    fn drain(&self) -> bool {
        let Ok(mut guard) = self.entry.lock() else {
            return false;
        };
        while guard.as_ref().is_some_and(|e| e.busy) {
            let Ok(next) = self.returned.wait(guard) else {
                return false;
            };
            guard = next;
        }
        let mut owner = guard.as_mut().and_then(|slot| slot.owner.take());
        drop(guard);
        let released = owner.as_mut().is_none_or(Owner::drain);
        drop(owner);
        released
    }

    fn finish(&self, released: bool) {
        if let Ok(mut guard) = self.entry.lock()
            && let Some(slot) = guard.as_mut()
        {
            slot.phase = if released { RELEASED } else { FAILED };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::os::fd::AsFd;
    use std::os::unix::net::UnixStream;
    use std::sync::atomic::AtomicUsize;
    use std::time::{Duration, Instant};

    struct Resource {
        drains: Arc<AtomicUsize>,
        release: Option<mpsc::Receiver<bool>>,
        duplicate: Option<OwnedFd>,
    }

    impl Owner for Resource {
        fn drain(&mut self) -> bool {
            self.drains.fetch_add(1, Ordering::SeqCst);
            self.release
                .as_ref()
                .is_none_or(|latch| latch.recv_timeout(Duration::from_secs(5)).unwrap())
        }
    }

    type Slot = Gate<Resource>;

    fn open(slot: &Slot, release: Option<mpsc::Receiver<bool>>) -> Arc<AtomicUsize> {
        slot.reserve("a").unwrap();
        let mut lease = slot.lease("a", true, false).unwrap();
        let drains = Arc::new(AtomicUsize::new(0));
        lease.owner = Some(Resource {
            drains: drains.clone(),
            release,
            duplicate: None,
        });
        lease.initialized = true;
        drains
    }

    fn until(mut ready: impl FnMut() -> bool) {
        let start = Instant::now();
        while !ready() {
            assert!(start.elapsed() < Duration::from_secs(3));
            thread::sleep(Duration::from_millis(1));
        }
    }

    #[test]
    fn stop_before_the_queued_open_cannot_be_overtaken() {
        static SLOT: Slot = Gate::new();
        SLOT.reserve("a").unwrap();
        assert!(SLOT.occupied().unwrap());
        assert_eq!(SLOT.stop("stale"), UNKNOWN);
        assert_eq!(SLOT.state("a"), RESERVED);
        assert_eq!(SLOT.stop("a"), DRAINING);
        assert!(SLOT.lease("a", true, false).is_err());
        until(|| SLOT.state("a") == RELEASED);
        assert!(SLOT.reserve("a").is_err());
        assert_eq!(SLOT.stop("a"), RELEASED);
        assert!(!SLOT.occupied().unwrap());
    }

    #[test]
    fn abort_wakes_a_worker_without_dropping_the_owner_under_it() {
        static SLOT: Slot = Gate::new();
        let drains = open(&SLOT, None);
        let lease = SLOT.lease("a", false, false).unwrap();
        let (tx, rx) = mpsc::sync_channel(1);
        lease.stop.bind(tx).unwrap();
        assert_eq!(SLOT.stop("a"), DRAINING);
        assert_eq!(SLOT.stop("a"), DRAINING);
        assert!(
            rx.recv_timeout(Duration::from_millis(200))
                .unwrap()
                .is_empty()
        );
        assert!(lease.stop.check().is_err());
        assert!(SLOT.reserve("b").is_err());
        assert!(SLOT.lease("a", false, false).is_err());
        assert_eq!(drains.load(Ordering::SeqCst), 0);
        drop(lease);
        until(|| SLOT.state("a") == RELEASED);
        assert_eq!(drains.load(Ordering::SeqCst), 1);
        SLOT.reserve("b").unwrap();
        assert_eq!(SLOT.stop("a"), UNKNOWN);
        assert_eq!(SLOT.state("b"), RESERVED);
        SLOT.stop("b");
        until(|| SLOT.state("b") == RELEASED);
    }

    #[test]
    fn a_saturated_inbox_still_accepts_stop_and_seals_the_slot() {
        static SLOT: Slot = Gate::new();
        let drains = open(&SLOT, None);
        let lease = SLOT.lease("a", false, false).unwrap();
        let (tx, rx) = mpsc::sync_channel(1);
        tx.send(vec![1]).unwrap();
        lease.stop.bind(tx).unwrap();
        assert_eq!(SLOT.stop("a"), DRAINING);
        assert_eq!(rx.try_recv().unwrap(), vec![1]);
        assert!(lease.stop.check().is_err());
        drop(lease);
        until(|| SLOT.state("a") == RELEASED);
        assert_eq!(drains.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn partial_open_never_accepts_work_and_retains_cleanup_responsibility() {
        static SLOT: Slot = Gate::new();
        SLOT.reserve("a").unwrap();
        let drains = Arc::new(AtomicUsize::new(0));
        let mut lease = SLOT.lease("a", true, false).unwrap();
        lease.owner = Some(Resource {
            drains: drains.clone(),
            release: None,
            duplicate: None,
        });
        drop(lease);
        assert!(SLOT.lease("a", false, false).is_err());
        assert!(SLOT.reserve("b").is_err());
        assert_eq!(SLOT.stop("a"), DRAINING);
        until(|| SLOT.state("a") == RELEASED);
        assert_eq!(drains.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn unknown_shutdown_never_becomes_success_on_duplicate_stop() {
        static SLOT: Slot = Gate::new();
        let (signal, barrier) = mpsc::channel();
        let drains = open(&SLOT, Some(barrier));
        SLOT.stop("a");
        until(|| drains.load(Ordering::SeqCst) == 1);
        assert_eq!(SLOT.stop("a"), DRAINING);
        assert!(SLOT.reserve("b").is_err());
        signal.send(false).unwrap();
        until(|| SLOT.state("a") == FAILED);
        assert_eq!(SLOT.stop("a"), FAILED);
        assert!(SLOT.reserve("b").is_err());
        assert_eq!(drains.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn an_unclaimed_copy_is_closed_on_stop_without_closing_the_original() {
        static SLOT: Slot = Gate::new();
        open(&SLOT, None);
        let (mut original, mut peer) = UnixStream::pair().unwrap();
        peer.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
        assert_eq!(SLOT.stage("a", || Err("descriptor")), Err("descriptor"));
        assert_eq!(SLOT.state("a"), READY);
        SLOT.stage("a", || Ok(original.as_fd().try_clone_to_owned().unwrap()))
            .unwrap();
        assert_eq!(SLOT.state("a"), COPIED);
        assert_eq!(SLOT.stage("a", || panic!()), Err("expired"));
        SLOT.stop("a");
        assert!(SLOT.lease("a", false, true).is_err());
        until(|| SLOT.state("a") == RELEASED);
        original.write_all(&[7]).unwrap();
        let mut data = [0; 1];
        peer.read_exact(&mut data).unwrap();
        assert_eq!(data, [7]);
        drop(original);
        assert_eq!(peer.read(&mut data).unwrap(), 0);
    }

    #[test]
    fn a_late_handoff_cannot_release_the_slot_until_owner_drop() {
        static SLOT: Slot = Gate::new();
        let (signal, barrier) = mpsc::channel();
        let drains = open(&SLOT, Some(barrier));
        let (original, mut peer) = UnixStream::pair().unwrap();
        SLOT.stage("a", || Ok(original.as_fd().try_clone_to_owned().unwrap()))
            .unwrap();
        let mut lease = SLOT.lease("a", false, true).unwrap();
        drop(original);
        assert_eq!(SLOT.stop("a"), DRAINING);
        let taken = lease.staged.take();
        lease.owner.as_mut().unwrap().duplicate = taken;
        drop(lease);
        until(|| drains.load(Ordering::SeqCst) == 1);
        peer.set_nonblocking(true).unwrap();
        assert_eq!(
            peer.read(&mut [0]).unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
        assert_eq!(SLOT.stop("a"), DRAINING);
        assert!(SLOT.reserve("b").is_err());
        signal.send(true).unwrap();
        until(|| SLOT.state("a") == RELEASED);
        assert_eq!(peer.read(&mut [0]).unwrap(), 0);
        assert_eq!(drains.load(Ordering::SeqCst), 1);
    }
}
