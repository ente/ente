use crate::ml_db::MlDb;
use crate::ml_store::Result;

pub(super) const CLUSTERING_VERSION_KEY: &str = "clustering_version";
pub(super) const GRAPH_CLUSTERING_VERSION: &str = "graph-1";
const REGROUPED_FACES_KEY: &str = "clustering.regrouped_faces";
const REGROUPED_AT_KEY: &str = "clustering.regrouped_at";
const REGROUPED_CAUGHT_UP_KEY: &str = "clustering.regrouped_caught_up";
const ADDED_FACES_KEY: &str = "clustering.added_faces";

const FIRST_GROWTH_REGROUP_FACES: usize = 50;
const GROWTH_PERCENT: usize = 15;
const MAXIMUM_REGROUP_AGE_MS: i64 = 30 * 24 * 60 * 60 * 1000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RegroupReason {
    FirstRun,
    Requested,
    BacklogDone,
    Growth,
    Age,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct Schedule {
    regrouped_faces: usize,
    regrouped_at_ms: i64,
    regrouped_caught_up: bool,
    added_faces: usize,
}

impl Schedule {
    pub(super) fn load(db: &MlDb) -> Result<Option<Self>> {
        if db.get_meta(CLUSTERING_VERSION_KEY)?.as_deref() != Some(GRAPH_CLUSTERING_VERSION) {
            return Ok(None);
        }
        let number = |key| -> Result<Option<i64>> {
            Ok(db.get_meta(key)?.and_then(|value| value.parse().ok()))
        };
        Ok(Some(Self {
            regrouped_faces: count(number(REGROUPED_FACES_KEY)?),
            regrouped_at_ms: number(REGROUPED_AT_KEY)?.unwrap_or(0),
            regrouped_caught_up: number(REGROUPED_CAUGHT_UP_KEY)? == Some(1),
            added_faces: count(number(ADDED_FACES_KEY)?),
        }))
    }

    pub(super) fn regrouped_caught_up(&self) -> bool {
        self.regrouped_caught_up
    }

    pub(super) fn due(
        &self,
        new_faces: usize,
        caught_up: bool,
        now_ms: i64,
    ) -> Option<RegroupReason> {
        let added_faces = self.added_faces + new_faces;
        if added_faces == 0 {
            None
        } else if caught_up && !self.regrouped_caught_up {
            Some(RegroupReason::BacklogDone)
        } else if self.regrouped_faces + added_faces >= next_regroup_at(self.regrouped_faces) {
            Some(RegroupReason::Growth)
        } else if now_ms - self.regrouped_at_ms >= MAXIMUM_REGROUP_AGE_MS {
            Some(RegroupReason::Age)
        } else {
            None
        }
    }

    pub(super) fn after_update(&self, new_faces: usize) -> Vec<(&'static str, String)> {
        vec![(ADDED_FACES_KEY, (self.added_faces + new_faces).to_string())]
    }
}

pub(super) fn forget(db: &MlDb) -> Result<()> {
    for key in [
        CLUSTERING_VERSION_KEY,
        REGROUPED_FACES_KEY,
        REGROUPED_AT_KEY,
        REGROUPED_CAUGHT_UP_KEY,
        ADDED_FACES_KEY,
    ] {
        db.delete_meta(key)?;
    }
    Ok(())
}

pub(super) fn after_regroup(
    faces: usize,
    now_ms: i64,
    caught_up: bool,
) -> Vec<(&'static str, String)> {
    vec![
        (CLUSTERING_VERSION_KEY, GRAPH_CLUSTERING_VERSION.to_owned()),
        (REGROUPED_FACES_KEY, faces.to_string()),
        (REGROUPED_AT_KEY, now_ms.to_string()),
        (REGROUPED_CAUGHT_UP_KEY, u8::from(caught_up).to_string()),
        (ADDED_FACES_KEY, "0".to_owned()),
    ]
}

fn next_regroup_at(faces: usize) -> usize {
    (faces + (faces * GROWTH_PERCENT).div_ceil(100)).max(FIRST_GROWTH_REGROUP_FACES)
}

fn count(value: Option<i64>) -> usize {
    value
        .and_then(|value| usize::try_from(value).ok())
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::{
        ADDED_FACES_KEY, CLUSTERING_VERSION_KEY, GRAPH_CLUSTERING_VERSION, MAXIMUM_REGROUP_AGE_MS,
        RegroupReason, Schedule, after_regroup, next_regroup_at,
    };
    use crate::ml_store::tests::open;

    fn regrouped(faces: usize, caught_up: bool) -> Schedule {
        Schedule {
            regrouped_faces: faces,
            regrouped_at_ms: 1_000,
            regrouped_caught_up: caught_up,
            added_faces: 0,
        }
    }

    fn with_added(schedule: Schedule, added_faces: usize) -> Schedule {
        Schedule {
            added_faces,
            ..schedule
        }
    }

    #[test]
    fn regroups_wait_for_fifty_faces_then_follow_fifteen_percent_growth() {
        let steps: Vec<usize> = [0, 43, 44, 50, 1_000, 10_000, 58_027]
            .into_iter()
            .map(next_regroup_at)
            .collect();
        assert_eq!(steps, [50, 50, 51, 58, 1_150, 11_500, 66_732]);
    }

    #[test]
    fn regroups_fall_due_on_growth_backlog_end_or_age_once_faces_were_added() {
        let settled = regrouped(1_000, true);
        assert_eq!(settled.due(0, true, i64::MAX), None);
        assert_eq!(with_added(settled, 100).due(49, true, 2_000), None);
        assert_eq!(
            with_added(settled, 100).due(50, true, 2_000),
            Some(RegroupReason::Growth)
        );
        assert_eq!(settled.due(150, true, 2_000), Some(RegroupReason::Growth));
        assert_eq!(
            settled.due(1, true, 1_000 + MAXIMUM_REGROUP_AGE_MS),
            Some(RegroupReason::Age)
        );
        let mid_backlog = regrouped(1_000, false);
        assert_eq!(mid_backlog.due(0, true, 2_000), None);
        assert_eq!(mid_backlog.due(1, false, 2_000), None);
        assert_eq!(
            with_added(mid_backlog, 1).due(0, true, 2_000),
            Some(RegroupReason::BacklogDone)
        );
    }

    #[test]
    fn the_schedule_exists_only_after_a_graph_regroup_and_counts_updates() {
        let (_directory, store) = open();
        let db = store.db();
        assert_eq!(Schedule::load(db).unwrap(), None);
        db.set_meta(CLUSTERING_VERSION_KEY, "graph-0").unwrap();
        assert_eq!(Schedule::load(db).unwrap(), None);

        for (key, value) in after_regroup(2_600, 7_000, false) {
            db.set_meta(key, &value).unwrap();
        }
        let schedule = Schedule::load(db).unwrap().unwrap();
        assert_eq!(
            schedule,
            Schedule {
                regrouped_faces: 2_600,
                regrouped_at_ms: 7_000,
                regrouped_caught_up: false,
                added_faces: 0,
            }
        );
        for (key, value) in schedule.after_update(40) {
            db.set_meta(key, &value).unwrap();
        }
        let updated = Schedule::load(db).unwrap().unwrap();
        assert_eq!(updated, with_added(schedule, 40));
        assert_eq!(
            db.get_meta(CLUSTERING_VERSION_KEY).unwrap().as_deref(),
            Some(GRAPH_CLUSTERING_VERSION)
        );
        db.set_meta(ADDED_FACES_KEY, "not a number").unwrap();
        assert_eq!(Schedule::load(db).unwrap().unwrap().added_faces, 0);
    }
}
