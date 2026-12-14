// Logic checks that need no Mac apps: run with scripts/test.sh (also runs
// before every build). Each scenario replays what the player reports, reading
// by reading, and checks when the notch's queue takes over.

import Foundation

var failures = 0, passed = 0
func expect(_ ok: Bool, _ name: String, line: Int = #line) {
    if ok { passed += 1 } else { failures += 1; print("✗ \(name) (line \(line))") }
}

typealias R = QueueHandoff.Reading
func play(_ k: String, _ pos: Double, _ dur: Double = 200) -> R { R(key: k, playing: true, position: pos, duration: dur) }
func paused(_ k: String, _ pos: Double, _ dur: Double = 200) -> R { R(key: k, playing: false, position: pos, duration: dur) }
let stopped = R(key: nil, playing: false, position: 0, duration: 0)

/// Feeds readings; returns the indices where the handoff fired.
func run(_ rs: [R], queued: Bool = true, _ h: inout QueueHandoff) -> [Int] {
    rs.enumerated().compactMap { h.update($1, queued: queued) ? $0 : nil }
}
func run(_ rs: [R], queued: Bool = true) -> [Int] { var h = QueueHandoff(); return run(rs, queued: queued, &h) }

// MARK: Queue handoff

// 1. Timer ticks reach the last 0.6 s: fire ahead, once.
expect(run([play("A", 100), play("A", 195), play("A", 199.5), play("A", 199.7)]) == [2], "fires ahead at the end, once")

// 2. Ticks miss the end and the app moves on to its own next song: fallback fires.
expect(run([play("A", 100), play("A", 196), play("B", 0.4)]) == [2], "fallback when the app's next song starts")

// 3. Gapless: the app jumped straight from A to B with no stop.
expect(run([play("A", 197.5), play("B", 0.1)]) == [1], "fallback on gapless change")

// 4. Song ends and the app stops (no Autoplay), track cleared.
expect(run([play("A", 197), stopped]) == [1], "fires when the app stops after the end")

// 5. Song ends, app pauses at the very end with the track still loaded.
expect(run([play("A", 197), paused("A", 199.8)]) == [1], "fires when paused at the very end")

// 6. User pauses a few seconds before the end: never plays the queue.
expect(run([play("A", 195), paused("A", 196), paused("A", 196)]).isEmpty, "pause near the end isn't an ending")

// 7. ...and then resumes: the handoff still happens at the real end.
expect(run([play("A", 195), paused("A", 196), play("A", 196), play("A", 199.6)]) == [3], "resume after pause, then end")

// 8. User picks another song mid-way: not an ending.
expect(run([play("A", 60), play("B", 0)]).isEmpty, "mid-song change isn't an ending")

// 9. User seeks back from the end: not an ending; the later real end is.
expect(run([play("A", 196), play("A", 30), play("B", 0)]).isEmpty, "seek back clears near-end")

// 10. Empty queue: nothing fires, and a song queued later still works for the next ending.
do {
    var h = QueueHandoff()
    expect(run([play("A", 196), play("B", 0)], queued: false, &h).isEmpty, "empty queue never fires")
    expect(run([play("B", 199.6)], queued: true, &h) == [0], "queue filled later fires at the next end")
}

// 11. Ahead fired; our queued song is slow to start and the app's Autoplay slips in first: no second fire.
expect(run([play("A", 199.5), play("A", 199.9), play("X", 0.5), play("Q", 0)]) == [0], "no double fire while the queued song starts")

// 12. Two queued songs in a row: each ending fires once.
do {
    var h = QueueHandoff()
    let fires = run([play("A", 199.5), play("Q1", 0), play("Q1", 100, 180), play("Q1", 179.6, 180), play("Q2", 0)], &h)
    expect(fires == [0, 3], "two queued songs, two handoffs")
}

// 13. Repeat-one: same song starts again and may hand off again.
do {
    var h = QueueHandoff()
    expect(run([play("A", 199.5)], &h) == [0], "repeat: first end")
    expect(run([play("A", 0), play("A", 100), play("A", 199.6)], &h) == [2], "repeat: second end")
}

// 14. Unknown duration (radio, some browsers): only an app change at a known end can fire.
expect(run([play("A", 500, 0), play("B", 0, 0)]).isEmpty, "unknown duration never fires")

// 15. Very short clip (≤ 10 s) is ignored.
expect(run([play("A", 9.6, 10), play("B", 0)]).isEmpty, "short clips ignored")

// 16. A reading past the end (extrapolated playhead) still fires.
expect(run([play("A", 201)]) == [0], "playhead past the end fires")

// 17. A stale reading of the old song after we moved on doesn't fire again.
expect(run([play("A", 199.5), play("Q", 1), play("A", 199.9), play("Q", 2)]) == [0], "stale reading ignored")

// 18. Stopped then nothing loaded, twice: one fire only.
expect(run([play("A", 198), stopped, stopped]) == [1], "stop fires once")

// 18b. A player's own "ended" after we already handed off doesn't fire again; one we missed does.
do {
    var h = QueueHandoff()
    _ = run([play("A", 199.5)], &h)
    expect(!h.ended(key: "A", queued: true), "ended after ahead: no double")
    expect(h.ended(key: "B", queued: true), "ended we missed: fires")
    expect(!h.ended(key: "B", queued: true), "ended twice: once")
    expect(!h.ended(key: "C", queued: false), "ended with empty queue: nothing")
    expect(run([play("B", 199.9), play("Q", 0)], &h).isEmpty, "after ended, the reading path doesn't fire again")
}

// 19. Next-check pacing: fast near the end, slow otherwise, never zero.
expect(QueueHandoff.nextCheck(play("A", 100)) == 5, "slow far from the end")
expect(QueueHandoff.nextCheck(play("A", 195)) == 0.15, "fast near the end")
expect(QueueHandoff.nextCheck(play("A", 190)) > 0 && QueueHandoff.nextCheck(play("A", 190)) <= 3, "lands just before the window")
expect(QueueHandoff.nextCheck(paused("A", 199)) == 1, "paused: slow")

// 20. Randomised stress: 5,000 random reading sequences. Whatever happens,
// one song ending never fires twice, and a pause before the last 1.5 s never fires.
do {
    var rng = SystemRandomNumberGenerator()
    var bad = 0
    for _ in 0..<5000 {
        var h = QueueHandoff()
        var firedFor = [String: Int]()
        let keys = ["Music|A|x", "Music|B|y", "Music|C|z"]
        var k = keys[0], pos = Double.random(in: 0...200, using: &rng)
        var prev = stopped
        for _ in 0..<40 {
            let roll = Int.random(in: 0..<10, using: &rng)
            var r: R
            switch roll {
            case 0: k = keys.randomElement(using: &rng)!; pos = 0; r = play(k, pos)
            case 1: r = paused(k, min(pos, 197))
                if h.update(r, queued: true) { bad += 1 } // pause before the end must not fire
                prev = r
                continue
            case 2: r = stopped
            default: pos += Double.random(in: 0...4, using: &rng); r = play(k, pos)
            }
            let before = h.handedOff
            // A song change is either an ending or a user skip, never both.
            let skipped = h.isUserSkip(previous: prev, now: r, playerFrontmost: Bool.random(using: &rng),
                                       secondsSinceOurCommand: Double.random(in: 0...10, using: &rng))
            prev = r
            let fired = h.update(r, queued: true)
            if fired && skipped { bad += 1 }
            if fired {
                let who = before == h.handedOff ? "?" : (h.handedOff ?? "?")
                firedFor[who, default: 0] += 1
                if who == "?" { bad += 1 }
                if pos < 1 && r.key == k && roll == 0 { /* change fired for the previous song: fine */ }
            }
            if roll == 0 { firedFor[k] = 0 } // a fresh play of a song may hand off again
            if firedFor.values.contains(where: { $0 > 1 }) { bad += 1; break }
        }
    }
    expect(bad == 0, "stress: no double fires, no fires on early pause, no change both ending and skip (\(bad) bad)")
}

// 21. A stale playhead (no real reading for a while; a seek in the player isn't announced)
// never ends a song; a fresh one does.
expect(run([R(key: "A", playing: true, position: 199.7, duration: 200, age: 9)]).isEmpty, "stale reading doesn't hand off")
expect(run([R(key: "A", playing: true, position: 199.7, duration: 200, age: 0.5)]) == [0], "fresh reading hands off")
do {
    let h = QueueHandoff()
    expect(h.wantsNearEndRefresh(play("A", 195), queued: true, alreadyFor: nil), "near the end: read the real playhead")
    expect(!h.wantsNearEndRefresh(play("A", 195), queued: true, alreadyFor: "A"), "...once per song")
    expect(h.wantsNearEndRefresh(R(key: "A", playing: true, position: 195, duration: 200, age: 6), queued: true, alreadyFor: "A"), "...and again while it's stale")
    expect(!h.wantsNearEndRefresh(play("A", 195), queued: false, alreadyFor: nil), "nothing queued: no extra reads")
    expect(QueueHandoff.resyncInterval(precise: false, watchingQueue: true) <= 2, "re-read every 2 s while songs are queued")
    expect(QueueHandoff.resyncInterval(precise: false, watchingQueue: false) >= 10, "rarely otherwise")
}

// 22. The queued song we just started arriving isn't another song ending, even if what
// played meanwhile (the player's own next song) looked near its end.
do {
    var h = QueueHandoff()
    expect(run([play("Music|A|x", 199.5)], &h) == [0], "awaited: first handoff")
    h.started(title: "Queued Song")
    expect(run([play("Music|X|y", 0.3), play("Music|X|y", 196), play("Music|Queued Song|z", 0.2)], &h).isEmpty, "awaited song's arrival: no second handoff")
    expect(run([play("Music|Queued Song|z", 199.6)], &h) == [0], "the queued song's own end still hands off")
}

// 23. Stopped at the end with nothing queued: picking another song later isn't an ending,
// but songs queued while it sits there start.
do {
    var h = QueueHandoff()
    expect(run([play("A", 197), paused("A", 199.9)], queued: false, &h).isEmpty, "ended with nothing queued")
    expect(run([play("B", 0.5)], queued: true, &h).isEmpty, "a song picked later isn't an ending")
    var h2 = QueueHandoff()
    _ = run([play("A", 197), paused("A", 199.9)], queued: false, &h2)
    expect(run([paused("A", 199.9)], queued: true, &h2) == [0], "queued while stopped at the end: starts")
    expect(run([paused("A", 199.9)], queued: true, &h2).isEmpty, "...once")
}

// 25. A Next from AirPods / Control Center / Siri is only seen after the player moved on:
// it counts as the user skipping (so the queue's head plays) only when it really looks like one.
do {
    let h = QueueHandoff()
    func skip(_ p: R, _ n: R, front: Bool = false, since: Double = 60, _ hh: QueueHandoff? = nil) -> Bool {
        (hh ?? h).isUserSkip(previous: p, now: n, playerFrontmost: front, secondsSinceOurCommand: since)
    }
    let a = play("Music|A|x", 60), b = play("Music|B|y", 0.4)
    expect(skip(a, b), "skip: AirPods Next mid-song plays the queue")
    expect(!skip(a, b, front: true), "skip: a pick in Music's own window is the user's choice")
    expect(!skip(a, b, since: 1), "skip: the notch's own command isn't a skip")
    expect(skip(a, b, since: 4.5), "skip: an old command of ours doesn't hide a real skip")
    expect(!skip(a, play("Music|B|y", 6)), "skip: a new song already well in isn't a fresh skip")
    expect(!skip(a, play("Spotify|B|y", 0.4)), "skip: another app starting isn't a skip in this one")
    expect(!skip(a, play("Music|A|x", 0.2)), "skip: the same song restarting isn't a skip")
    expect(!skip(play("Music|A|x", 1.5), b), "skip: in a song's first seconds (Previous goes back a song)")
    expect(!skip(paused("Music|A|x", 60), b), "skip: skipping while paused doesn't start the queue")
    expect(!skip(a, paused("Music|B|y", 0)), "skip: a new song that isn't playing isn't a skip")
    expect(!skip(play("Music|A|x", 60, 0), b), "skip: unknown length can't tell")
    expect(!skip(play("Music|A|x", 196), b), "skip: near the end it's an ending, not a skip")
    expect(!skip(R(key: nil, playing: false, position: 0, duration: 0), b), "skip: nothing before isn't a skip")
    // The queued song we started, arriving late (a catalogue song can take a while):
    var w = QueueHandoff()
    w.started(title: "Queued Song")
    expect(!skip(a, play("Music|Queued Song|z", 0.5), since: 9, w), "skip: our queued song arriving late isn't a skip")
    // Near-end handoff, then the queued song arriving: one handoff, never also a skip.
    var e = QueueHandoff()
    let end = play("Music|A|x", 199.5)
    expect(run([end], &e) == [0], "skip: near-end handoff fires")
    e.started(title: "Q")
    let q = play("Music|Q|z", 0.3)
    expect(!skip(end, q, since: 5, e) && run([q], &e).isEmpty, "skip: near-end handoff isn't counted again as a skip")
    // The player's own next song at the end (handoff missed): the ending fires, the skip doesn't.
    var f = QueueHandoff()
    let late = play("Music|A|x", 197)
    _ = run([late], &f)
    expect(run([b], &f) == [0] && !skip(late, b, f), "skip: a missed ending counts once, as an ending")
}

// 26. Only the newest pick plays: rapid picks across players, an older one landing late.
do {
    typealias P = PlayArbiter.Player
    var a = PlayArbiter()
    let m1 = a.request(.music), y2 = a.request(.youtube)
    expect(!a.isCurrent(m1) && a.isCurrent(y2), "arbiter: the newest pick is current")
    expect(a.toStop(afterStarting: .music, gen: m1) == [.music], "arbiter: an older Music pick landing after YouTube is stopped")
    expect(a.toStop(afterStarting: .youtube, gen: y2) == [.music, .spotify], "arbiter: the newest pick stops every other player")
    var b = PlayArbiter()
    let s1 = b.request(.music); _ = b.request(.music)
    expect(b.toStop(afterStarting: .music, gen: s1).isEmpty, "arbiter: two Music picks: the older doesn't stop Music (the newer replaces it)")

    // Randomised: picks fired in bursts; Music and Spotify commands (plays and pauses) run in
    // order on one script queue, at any moment; YouTube starts at once. After it all settles,
    // exactly the newest pick's player plays.
    enum Job { case play(P, Int), pause(P) }
    var bad = 0
    for _ in 0..<5000 {
        var arb = PlayArbiter(), playing = Set<P>(), queue: [Job] = []
        func stop(_ ps: Set<P>) {
            for p in ps { if p == .youtube { playing.remove(.youtube) } else { queue.append(.pause(p)) } }
        }
        var picks = Int.random(in: 2...5)
        while picks > 0 || !queue.isEmpty {
            if picks > 0 && (queue.isEmpty || Bool.random()) {
                picks -= 1
                let p = P.allCases.randomElement()!
                let g = arb.request(p)
                if p == .youtube { playing.insert(.youtube); stop(arb.toStop(afterStarting: .youtube, gen: g)) }
                else { queue.append(.play(p, g)) }
            } else {
                switch queue.removeFirst() {
                case let .play(p, g): playing.insert(p); stop(arb.toStop(afterStarting: p, gen: g))
                case let .pause(p): playing.remove(p)
                }
            }
        }
        if playing != [arb.target!] { bad += 1 }
    }
    expect(bad == 0, "arbiter stress: after rapid picks only the newest pick's player plays (\(bad) bad)")
}

// 27. Calls turn the music down and back exactly; nothing can leave it turned down.
do {
    expect(CallDuck.duckedLevel(40) == 10 && CallDuck.duckedLevel(100) == 25, "duck: a quarter")
    expect(CallDuck.duckedLevel(8) == 3, "duck: at least 3")
    expect(CallDuck.duckedLevel(2) == 2 && CallDuck.duckedLevel(0) == 0, "duck: never louder than it was")
    var d = CallDuck()
    expect(d.callStarted(app: "Music", volume: 40) == 10, "duck: call turns Music down")
    expect(d.toRestore == ["Music": 40], "duck: call over puts back the volume from before")
    // The restore didn't happen (Music closed, or a new call before it ran): the next call
    // must not take the turned-down volume as the one to go back to.
    expect(d.callStarted(app: "Music", volume: 10) == 10 && d.toRestore == ["Music": 40], "duck: a second call keeps the first volume")
    _ = d.callStarted(app: "Spotify", volume: 60)
    expect(d.toRestore == ["Music": 40, "Spotify": 60], "duck: each player is put back")
    d.restored(app: "Music")
    expect(d.toRestore == ["Spotify": 60], "duck: forgotten only once put back")
    // A quit during a call: saved, and put back after the next launch.
    let again = CallDuck(saved: d.saved)
    expect(again.toRestore == ["Spotify": 60], "duck: survives a quit")
    d.restored(app: "Spotify")
    expect(d.saved == nil && CallDuck(saved: nil).toRestore.isEmpty, "duck: nothing saved once all is back")
    // Randomised: calls start and end, restores succeed or fail (player closed), the app quits:
    // whenever everything has been put back, each player is at the volume it had before any call.
    var bad = 0
    for _ in 0..<5000 {
        var real = ["Music": Int.random(in: 0...100), "Spotify": Int.random(in: 0...100)]
        var before = real // the user's own volumes
        var duck = CallDuck(), inCall = false
        for _ in 0..<30 {
            switch Int.random(in: 0..<5) {
            case 0 where !inCall: // call starts while one plays
                inCall = true
                let app = Bool.random() ? "Music" : "Spotify"
                real[app] = duck.callStarted(app: app, volume: real[app]!)
            case 1 where inCall: inCall = false
            case 2 where !inCall: // a restore attempt, each player open or not
                for (app, v) in duck.toRestore where Bool.random() { real[app] = v; duck.restored(app: app) }
            case 3: duck = CallDuck(saved: duck.saved) // quit and relaunch
            case 4 where !inCall && duck.toRestore.isEmpty: // the user sets a volume themselves
                let app = Bool.random() ? "Music" : "Spotify"
                real[app] = Int.random(in: 0...100); before[app] = real[app]
            default: break
            }
        }
        if !inCall { for (app, v) in duck.toRestore { real[app] = v; duck.restored(app: app) } }
        if !inCall && real != before { bad += 1 }
    }
    expect(bad == 0, "duck stress: after calls, failed restores and quits, every volume comes back exactly (\(bad) bad)")
}

// 24. Whole sessions, simulated (Tests/LogicChecks/Simulation.swift): every real song end with
// songs queued hands off; nothing else does; never twice; never cutting a song short.
expect(runSimulations(sessions: 2000), "simulated sessions: no missed, false, double or cut-short handoffs")

print(failures == 0 ? "Logic checks: all \(passed) passed" : "Logic checks: \(failures) failed, \(passed) passed")
exit(failures == 0 ? 0 : 1)
