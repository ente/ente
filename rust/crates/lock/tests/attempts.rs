use ente_lock::Attempt;

#[test]
fn reserves_the_attempt_before_the_result_is_known() {
    let mut state = Attempt {
        failed_attempts: 0,
        cooldown_until: None,
    };
    let mut now = 5000;
    for delay in [
        0, 0, 0, 0, 30_000, 60_000, 120_000, 240_000, 480_000, 960_000,
    ] {
        let count = state.failed_attempts;
        state = state.status(now, true).reservation.unwrap();
        assert_eq!(state.failed_attempts, count + 1);
        assert_eq!(state.cooldown_until, (delay > 0).then_some(now + delay));
        if delay > 0 {
            let status = state.status(now + 1, true);
            assert!(status.reservation.is_none());
            assert_eq!(status.remaining_ms, delay - 1);
        }
        now += delay;
    }
    let signed_in = state.status(now, true);
    assert!(signed_in.logout);
    assert!(signed_in.reservation.is_none());
    let offline = state.status(now, false);
    assert!(!offline.logout);
    assert_eq!(offline.reservation.unwrap().failed_attempts, 11);
}

#[test]
fn a_deadline_from_another_boot_is_bounded_by_the_current_penalty() {
    let state = Attempt {
        failed_attempts: 5,
        cooldown_until: Some(1_000_000),
    };
    assert_eq!(state.status(20, true).remaining_ms, 30_000);
    let offline = Attempt {
        failed_attempts: 80,
        cooldown_until: None,
    };
    assert!(
        offline
            .status(20, false)
            .reservation
            .unwrap()
            .cooldown_until
            .unwrap()
            > 20
    );
}
