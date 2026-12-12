//! Own the shared WorkBuddy hourglass on a worker thread and return bounded binary frames.

mod physics;

use physics::{Counts, Simulation, MAX_GRAINS};
use serde::Deserialize;
use std::{
    collections::VecDeque,
    sync::{Arc, Condvar, Mutex, OnceLock},
    thread,
    time::Duration,
};
use tokio::sync::oneshot;

const MAX_PENDING: usize = 8;
const RETIRED_LIMIT: usize = 32;
const RESPONSE_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Action {
    Still,
    Tap,
    Flow,
    Step,
    Close,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Request {
    session_id: String,
    action: Action,
    upper_count: u16,
    lower_count: u16,
    elapsed_ms: f32,
    target_lower: Option<u16>,
}

impl Request {
    fn validate(&self) -> Result<(), String> {
        if self.session_id.is_empty()
            || self.session_id.len() > 64
            || !self
                .session_id
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
            || self.counts().total() > MAX_GRAINS
            || !self.elapsed_ms.is_finite()
            || self.elapsed_ms < 0.0
        {
            return Err("沙漏请求参数无效。".into());
        }
        if self.action == Action::Flow
            && !self
                .target_lower
                .is_some_and(|target| usize::from(target) <= self.counts().total())
        {
            return Err("沙漏目标沙量无效。".into());
        }
        Ok(())
    }

    fn counts(&self) -> Counts {
        Counts {
            upper: self.upper_count,
            lower: self.lower_count,
        }
    }
}

#[derive(Default)]
pub struct Controller {
    shared: Arc<Shared>,
    started: OnceLock<Result<(), String>>,
    #[cfg(all(windows, feature = "ui-test"))]
    counters: Mutex<[u64; 5]>,
}

impl Controller {
    #[cfg(all(windows, feature = "ui-test"))]
    pub fn counters(&self) -> serde_json::Value {
        let [still, tap, flow, step, close] = *self.counters.lock().unwrap();
        serde_json::json!({"still":still, "tap":tap, "flow":flow, "step":step, "close":close})
    }

    pub async fn frame(&self, request: Request) -> Result<Vec<u8>, String> {
        request.validate()?;
        #[cfg(all(windows, feature = "ui-test"))]
        let action = request.action;
        self.started
            .get_or_init(|| {
                let shared = Arc::clone(&self.shared);
                thread::Builder::new()
                    .name("tokenbar-sand".into())
                    .spawn(move || worker(shared))
                    .map(|_| ())
                    .map_err(|_| "无法启动沙漏物理线程。".into())
            })
            .as_ref()
            .map_err(Clone::clone)?;

        let (reply, received) = oneshot::channel();
        {
            let mut mailbox = self.shared.mailbox.lock().unwrap();
            // Replace an unstarted step with the latest one, while leaving user actions in order.
            if request.action == Action::Step
                && mailbox.pending.back().is_some_and(|work| {
                    work.request.action == Action::Step
                        && work.request.session_id == request.session_id
                })
            {
                mailbox.pending.pop_back();
            }
            if mailbox.pending.len() >= MAX_PENDING {
                return Err("沙漏请求过于频繁。".into());
            }
            let generation = mailbox.generation;
            mailbox.pending.push_back(Work {
                request,
                reply,
                generation,
            });
        }
        self.shared.ready.notify_one();
        let result = tokio::time::timeout(RESPONSE_TIMEOUT, received)
            .await
            .map_err(|_| "沙漏帧请求超时。")?
            .map_err(|_| "沙漏帧请求已取消。")?;
        #[cfg(all(windows, feature = "ui-test"))]
        if result.is_ok() {
            self.counters.lock().unwrap()[action as usize] += 1;
        }
        result
    }

    pub fn clear(&self) {
        {
            let mut mailbox = self.shared.mailbox.lock().unwrap();
            mailbox.generation = mailbox.generation.wrapping_add(1);
            mailbox.clear = true;
            while let Some(work) = mailbox.pending.pop_front() {
                if work.request.action == Action::Still {
                    remember_retired(&mut mailbox.discarded_sessions, work.request.session_id);
                }
            }
        }
        self.shared.ready.notify_one();
    }
}

impl Drop for Controller {
    fn drop(&mut self) {
        {
            let mut mailbox = self.shared.mailbox.lock().unwrap();
            mailbox.shutdown = true;
            mailbox.pending.clear();
        }
        self.shared.ready.notify_one();
    }
}

#[derive(Default)]
struct Shared {
    mailbox: Mutex<Mailbox>,
    ready: Condvar,
}

#[derive(Default)]
struct Mailbox {
    pending: VecDeque<Work>,
    discarded_sessions: VecDeque<String>,
    generation: u64,
    clear: bool,
    shutdown: bool,
}

struct Work {
    request: Request,
    reply: oneshot::Sender<Result<Vec<u8>, String>>,
    generation: u64,
}

fn worker(shared: Arc<Shared>) {
    let mut machine = Machine::default();
    loop {
        let mut mailbox = shared
            .ready
            .wait_while(shared.mailbox.lock().unwrap(), |mailbox| {
                !mailbox.shutdown && !mailbox.clear && mailbox.pending.is_empty()
            })
            .unwrap();
        if mailbox.shutdown {
            return;
        }
        if mailbox.clear {
            mailbox.clear = false;
            let discarded = std::mem::take(&mut mailbox.discarded_sessions);
            drop(mailbox);
            machine.clear();
            for session_id in discarded {
                remember_retired(&mut machine.retired, session_id);
            }
            continue;
        }
        let work = mailbox.pending.pop_front().unwrap();
        drop(mailbox);
        if work.reply.is_closed() {
            continue;
        }
        let result = machine.frame(work.request);
        let mailbox = shared.mailbox.lock().unwrap();
        if !mailbox.shutdown && work.generation == mailbox.generation {
            let _ = work.reply.send(result);
        }
    }
}

#[derive(Default)]
struct Machine {
    session: Option<Session>,
    retired: VecDeque<String>,
}

fn remember_retired(retired: &mut VecDeque<String>, id: String) {
    if !retired.contains(&id) {
        if retired.len() == RETIRED_LIMIT {
            retired.pop_front();
        }
        retired.push_back(id);
    }
}

impl Machine {
    fn clear(&mut self) {
        if let Some(session) = self.session.take() {
            remember_retired(&mut self.retired, session.id);
        }
    }

    fn frame(&mut self, request: Request) -> Result<Vec<u8>, String> {
        let counts = request.counts();
        if request.action == Action::Still {
            if self.retired.contains(&request.session_id) {
                return Err("沙漏会话已关闭。".into());
            }
            let still = Simulation::still(counts)?;
            if self
                .session
                .as_ref()
                .is_some_and(|session| session.id != request.session_id)
            {
                self.clear();
            }
            self.session = Some(Session {
                id: request.session_id,
                counts,
                simulation: None,
                last_frame: still.clone(),
                active: false,
            });
            return Ok(still);
        }

        let session = self
            .session
            .as_mut()
            .filter(|session| session.id == request.session_id)
            .ok_or("沙漏会话已关闭。")?;
        if request.action == Action::Close {
            self.clear();
            return Ok(Vec::new());
        }
        if session.counts.total() != counts.total() {
            return Err("沙漏总沙量已变化，请重绘首帧。".into());
        }
        if counts.total() == 0 || (request.action == Action::Step && !session.active) {
            return Ok(session.last_frame.clone());
        }
        let action = request.action;
        if action == Action::Flow
            && session.simulation.is_none()
            && request.target_lower == Some(session.counts.lower)
        {
            return Ok(session.last_frame.clone());
        }
        if session.simulation.is_none() {
            session.simulation = Some(Simulation::new(session.counts)?);
        }
        let simulation = session.simulation.as_mut().unwrap();
        let elapsed = match action {
            Action::Tap => {
                simulation.tap();
                0.0
            }
            Action::Flow => {
                simulation.flow(request.target_lower.unwrap());
                0.0
            }
            Action::Step => request.elapsed_ms.min(100.0) / 1000.0,
            Action::Still | Action::Close => unreachable!(),
        };
        session.active = simulation.step(elapsed);
        session.last_frame = simulation.frame(session.active)?;
        Ok(session.last_frame.clone())
    }
}

struct Session {
    id: String,
    counts: Counts,
    simulation: Option<Simulation>,
    last_frame: Vec<u8>,
    active: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(session_id: &str, action: Action, upper: u16, lower: u16) -> Request {
        Request {
            session_id: session_id.into(),
            action,
            upper_count: upper,
            lower_count: lower,
            elapsed_ms: 1000.0 / 24.0,
            target_lower: None,
        }
    }

    fn lower_count(frame: &[u8]) -> usize {
        frame[4..]
            .chunks_exact(16)
            .filter(|grain| grain[14] == 1)
            .count()
    }

    #[test]
    fn static_frame_is_bounded_and_matches_the_physical_world() {
        for (upper, lower) in [(0, 0), (5390, 0), (0, 5390), (2700, 2690)] {
            let counts = Counts { upper, lower };
            let frame = Simulation::still(counts).unwrap();
            let world = Simulation::new(counts);
            let mut world = world.unwrap();
            assert_eq!(frame, world.frame(false).unwrap());
            assert_eq!(&frame[..2], &[1, 0]);
            assert_eq!(u16::from_le_bytes([frame[2], frame[3]]), upper + lower);
            assert_eq!(frame.len(), 4 + 16 * counts.total());
            assert_eq!(lower_count(&frame), usize::from(lower));
            for (index, grain) in frame[4..].chunks_exact(16).enumerate() {
                assert_eq!(u16::from_le_bytes([grain[12], grain[13]]), index as u16);
                assert_eq!(grain[15], 0);
                for coord in grain[..12].chunks_exact(4) {
                    assert!(f32::from_le_bytes(coord.try_into().unwrap()).is_finite());
                }
            }
        }
        assert!(request("one", Action::Still, 5390, 1).validate().is_err());
    }

    #[test]
    fn repeated_taps_and_flow_keep_the_same_grains_and_settle_at_the_target() {
        let mut machine = Machine::default();
        let initial = machine
            .frame(request("one", Action::Still, 420, 35))
            .unwrap();
        assert!(machine.session.as_ref().unwrap().simulation.is_none());
        let tap = machine.frame(request("one", Action::Tap, 420, 35)).unwrap();
        assert_eq!(tap[1], 1);
        let hop = machine
            .frame(request("one", Action::Step, 420, 35))
            .unwrap();
        assert_ne!(&initial[4..], &hop[4..]);
        assert_eq!(lower_count(&hop), 35);
        machine.frame(request("one", Action::Tap, 420, 35)).unwrap();
        let turned = machine
            .frame(request("one", Action::Step, 420, 35))
            .unwrap();
        assert_ne!(hop, turned);

        let mut flow = request("one", Action::Flow, 420, 35);
        flow.target_lower = Some(36);
        let mut frame = machine.frame(flow).unwrap();
        assert_eq!(frame[1], 1);
        for _ in 0..150 {
            if frame[1] == 0 {
                break;
            }
            frame = machine
                .frame(request("one", Action::Step, 419, 36))
                .unwrap();
            assert!(lower_count(&frame) <= 36);
        }
        assert_eq!(frame[1], 0);
        assert_eq!(lower_count(&frame), 36);
        assert_eq!(
            machine
                .frame(request("one", Action::Step, 419, 36))
                .unwrap(),
            frame
        );
        for (before, after) in initial[4..]
            .chunks_exact(16)
            .zip(frame[4..].chunks_exact(16))
        {
            assert_eq!(&before[8..14], &after[8..14]);
        }
        machine.clear();
        assert!(machine.session.is_none());
    }

    #[tokio::test]
    async fn hides_and_releases_sessions_without_allowing_stale_commands() {
        let controller = Controller::default();
        let old = request("old", Action::Still, 50, 10);
        controller.frame(old).await.unwrap();
        controller
            .frame(request("old", Action::Tap, 50, 10))
            .await
            .unwrap();
        controller.clear();
        let fresh = controller
            .frame(request("new", Action::Still, 10, 50))
            .await
            .unwrap();
        assert_eq!(lower_count(&fresh), 50);
        for action in [Action::Still, Action::Tap, Action::Step, Action::Close] {
            assert!(controller
                .frame(request("old", action, 50, 10))
                .await
                .is_err());
        }
        assert_eq!(
            controller
                .frame(request("new", Action::Step, 10, 50))
                .await
                .unwrap(),
            fresh
        );
        assert!(controller
            .frame(request("new", Action::Close, 0, 0))
            .await
            .unwrap()
            .is_empty());
        assert!(controller
            .frame(request("new", Action::Still, 10, 50))
            .await
            .is_err());
    }

    #[tokio::test]
    async fn skips_a_request_whose_caller_already_canceled() {
        let controller = Controller::default();
        {
            let (reply, canceled) = oneshot::channel();
            drop(canceled);
            let mut mailbox = controller.shared.mailbox.lock().unwrap();
            mailbox.pending.push_back(Work {
                request: request("canceled", Action::Still, 7, 2),
                reply,
                generation: 0,
            });
        }
        // Had the canceled request bound its session, the new first frame would retire that ID.
        controller
            .frame(request("new", Action::Still, 5, 4))
            .await
            .unwrap();
        assert!(controller
            .frame(request("canceled", Action::Still, 7, 2))
            .await
            .is_ok());
    }

    #[tokio::test]
    async fn hide_retires_an_unstarted_first_frame() {
        let controller = Controller::default();
        let (reply, canceled) = oneshot::channel();
        controller
            .shared
            .mailbox
            .lock()
            .unwrap()
            .pending
            .push_back(Work {
                request: request("old", Action::Still, 7, 2),
                reply,
                generation: 0,
            });
        controller.clear();
        assert!(canceled.await.is_err());
        assert!(controller
            .frame(request("old", Action::Still, 7, 2))
            .await
            .is_err());
        assert!(controller
            .frame(request("new", Action::Still, 7, 2))
            .await
            .is_ok());
    }
}
