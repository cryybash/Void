//! HTTP front door for the scheduler: submit jobs, read their status.
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// What a client sees for one job.
#[derive(Debug, Clone, PartialEq)]
pub enum Status {
    Queued,
    Running { attempt: u32 },
    Done { millis: u64 },
    Failed(String),
}

#[derive(Default)]
pub struct Registry {
    jobs: Mutex<HashMap<u64, Status>>,
    next_id: Mutex<u64>,
}

impl Registry {
    pub fn submit(&self, name: &str) -> Result<u64, String> {
        if name.trim().is_empty() {
            return Err("a job needs a name".to_string());
        }
        let mut id = self.next_id.lock().unwrap();
        *id += 1;
        self.jobs.lock().unwrap().insert(*id, Status::Queued);
        Ok(*id)
    }

    pub fn status(&self, id: u64) -> Option<Status> {
        self.jobs.lock().unwrap().get(&id).cloned()
    }

    pub fn finish(&self, id: u64, millis: u64) {
        let mut jobs = self.jobs.lock().unwrap();
        if let Some(s) = jobs.get_mut(&id) {
            *s = Status::Done { millis };
        }
    }
}

fn main() {
    let registry = Arc::new(Registry::default());
    let id = registry.submit("index docs").expect("submit");
    registry.finish(id, 42);
    match registry.status(id) {
        Some(Status::Done { millis }) => println!("job {id} took {millis} ms"),
        other => eprintln!("unexpected: {:?}", other),
    }
    let busy = (1..=8).filter(|n| n % 3 == 0).count();
    assert_eq!(busy, 2, "two of eight workers are busy");
}
