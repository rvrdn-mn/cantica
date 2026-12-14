// Whole listening sessions, simulated: a player (with Autoplay), a person
// (pauses, seeks, skips, adds and removes queued songs) and the app's way of
// reading the player: broadcasts on changes, a re-read timer, the queue timer,
// answers that take time, and a busy Mac that sometimes fires timers late.
// The app's own rules decide everything: QueueHandoff.update / nextCheck /
// wantsNearEndRefresh / resyncInterval are the code the app runs.
//
// What must hold, whatever happens:
//  - every song that really ends while songs are queued hands off to the queue
//    (just ahead of its end, or at most 3 s after it);
//  - nothing else ever hands off (a skip mid-song, a pause), never twice for one
//    song, and never cutting a song short by more than 1.5 s.

import Foundation

struct SimRNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
}

struct SimResult {
    var sessions = 0, ends = 0, ahead = 0, late = 0, races = 0, blind = 0, resumed = 0, missed = 0, cutShort = 0, falseFires = 0, doubles = 0
    var worstLate = 0.0
    var examples: [String] = []
    var bad: Int { missed + cutShort + falseFires + doubles }
}

/// - unseenSeeks: seeks made in the player's own window, which it doesn't announce (Music).
func simulate(sessions: Int, seed: UInt64, unseenSeeks: Bool, traceApp: Bool = false) -> SimResult {
    var g = SimRNG(s: seed | 1)
    func rnd(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &g) }
    func chance(_ p: Double) -> Bool { rnd(0, 1) < p }
    var res = SimResult()
    let dt = 0.05, never = Double.infinity

    for _ in 0..<sessions {
        res.sessions += 1
        var log: [String] = []
        var t = 0.0
        func note(_ s: String) { log.append(String(format: "%7.2f ", t) + s) }
        var touches: [(at: Double, left: Double)] = []  // the person's touches: seconds left before or after it
        var seeks: [Int: [(at: Double, left: Double)]] = [:]
        var queuedAt = -99.0
        func touch(_ before: Double, _ after: Double = 99) { touches.append((t, min(before, after))) }
        // How long a seek can go unseen: until the next re-read and its answer (Music),
        // or until its broadcast and answer arrive (players that announce seeks).
        // (re-read interval + its timer tolerance, the query, one queue tick.)
        let blindFor = unseenSeeks ? QueueHandoff.resyncInterval(precise: false, watchingQueue: true) * 4 / 3 + 1.1 : 1.0
        var emptiedAt: [Double] = []

        // The player.
        var inst = 0, key: String? = "S0", dur = rnd(30, 360), playing = true
        var pos = rnd(0, dur - 1)
        var endedAt: [Int: Double] = [:], endedQueued: [Int: Bool] = [:]
        var credited: [Int: Int] = [:], creditAt: [Int: Double] = [:]
        var startedAt: [Int: Double] = [0: 0]
        // The queue (the notch's).
        var queue = Int.random(in: 0...3, using: &g)
        var queuedStart: (at: Double, key: String)? = nil
        var handoffs = 0
        var lateQueue: Set<Int> = []
        var replayOf: [Int: Int] = [:]
        // The app's view.
        var h = QueueHandoff()
        var bKey = key, bPlaying = playing, bPos = pos, bAt = 0.0, bDur = dur
        var nearEndFor: String?
        // NowPlaying.refresh: one query at a time; asks meanwhile become one more query after it.
        var running: (start: Double, done: Double)? = nil
        var answer: (key: String?, playing: Bool, pos: Double, dur: Double, at: Double)? = nil
        var pendingAsk = false
        var notices: [Double] = [] // broadcasts on their way to the app
        var queueTick = 0.0, resync = 0.0
        let length = rnd(300, 1800)

        func late(_ x: Double) -> Double { chance(0.03) ? x + rnd(0, 1.5) : x } // a busy Mac
        func reading() -> QueueHandoff.Reading {
            .init(key: bKey, playing: bPlaying, position: bPos + (bPlaying ? t - bAt : 0), duration: bDur, age: t - bAt)
        }
        func ask() {
            if running != nil { pendingAsk = true; return }
            let lat = rnd(0.02, 0.4)
            running = (t, t + lat)
            answer = nil
        }
        func broadcast() { notices.append(t + rnd(0.02, 0.4)) }
        func scheduleResync() {
            // NowPlaying: only while playing; a timer with tolerance interval / 3.
            guard bPlaying else { resync = never; return }
            let i = QueueHandoff.resyncInterval(precise: false, watchingQueue: queue > 0)
            resync = late(t + i * rnd(1, 4.0 / 3))
        }
        func start(_ k: String) {
            inst += 1; key = k; dur = chance(0.05) ? rnd(11, 30) : rnd(30, 360); pos = 0; playing = true
            startedAt[inst] = t
            broadcast()
        }
        func advance() { // App.advanceQueueIfNeeded
            let r = reading()
            if traceApp, (QueueHandoff.left(r) ?? 99) <= 8 || dur - pos <= 8 {
                note(String(format: "  app: %@ %.1f/%.1f %@ age %.1f queue %d (player #%d %.1f/%.1f)", r.key ?? "-", r.position, r.duration, r.playing ? "playing" : "paused", r.age, queue, inst, pos, dur))
            }
            if h.wantsNearEndRefresh(r, queued: queue > 0, alreadyFor: nearEndFor) { nearEndFor = r.key; ask() }
            if h.update(r, queued: queue > 0) {
                queue -= 1
                note(String(format: "HANDOFF (app saw %@ %.1f/%.1f; player at #%d %.1f/%.1f %@)", r.key ?? "-", r.position, r.duration, inst, pos, dur, playing ? "playing" : "paused"))
                handoffs += 1
                queuedStart = (t + rnd(0.2, 2.5), "queued-\(handoffs)-") // Music answers the play command
                h.started(title: "queued-\(handoffs)-")
                // Which song was this for?
                let left = dur - pos
                let recent = endedAt.filter { t - $0.value <= 3 }.max { $0.value < $1.value }
                var who: Int?, kind = ""
                if key != nil, endedAt[inst] == nil, left <= 1.5 + 0.01 { // ahead, or stopped at the very end
                    who = inst; kind = "ahead"
                } else if let (i, e) = recent, t - (startedAt[inst] ?? 0) <= 3.05 || key == nil || endedAt[inst] != nil {
                    who = i; kind = "late"; res.worstLate = max(res.worstLate, t - e)
                } else if key != nil, !playing, endedAt[inst] != nil || replayOf[inst].map({ endedAt[$0] != nil }) == true {
                    who = inst; kind = "resumed" // stopped at the end of a song; songs queued later start
                } else if key != nil, endedAt[inst] == nil, playing, left <= 8 {
                    who = inst; kind = "cut"
                }
                let bad = who == nil || kind == "cut" || (credited[who!] ?? 0) > 0
                // The person paused, skipped or seeked in a song's last seconds and the app couldn't
                // yet know: indistinguishable from the song ending, so not held against it.
                let raced = touches.contains(where: { t - $0.at <= blindFor + 0.5 + min($0.left, h.window) && $0.left <= h.window + blindFor + 0.5 })
                if bad, raced {
                    res.races += 1
                    if let who, credited[who] == nil { credited[who] = 1; creditAt[who] = t } // it did move on to the queue
                } else if let who, !bad || kind == "cut" || (credited[who] ?? 0) > 0 {
                    switch kind { case "ahead": res.ahead += 1; case "late": res.late += 1; case "resumed": res.resumed += 1; default: break }
                    if kind == "cut" {
                        res.cutShort += 1
                        if res.examples.count < 6 { res.examples.append("cut \(String(format: "%.1f", left)) s short:\n" + log.suffix(14).joined(separator: "\n")) }
                    }
                    credited[who, default: 0] += 1; creditAt[who] = creditAt[who] ?? t
                    if credited[who]! > 1 { res.doubles += 1; if res.examples.count < 6 { res.examples.append("double for #\(who):\n" + log.suffix(14).joined(separator: "\n")) } }
                } else {
                    res.falseFires += 1
                    if res.examples.count < 6 { res.examples.append(String(format: "false handoff (#%d %.1f/%.1f playing %@):\n", inst, pos, dur, playing ? "yes" : "no") + log.suffix(14).joined(separator: "\n")) }
                }
            }
            queueTick = queue > 0 ? late(t + QueueHandoff.nextCheck(r) * rnd(1, 1.05)) : never
        }

        while t < length {
            t += dt
            // The player plays.
            if playing, key != nil {
                pos += dt
                if pos >= dur {
                    pos = dur
                    endedAt[inst] = t; endedQueued[inst] = queue > 0
                    if t - queuedAt < 0.6 { lateQueue.insert(inst) }
                    note("END #\(inst) (queue \(queue))")
                    let roll = rnd(0, 1)
                    if roll < 0.7 { start("S\(inst + 1)") }                  // Autoplay / its next track
                    else if roll < 0.85 { playing = false; broadcast() }     // stops at the end
                    else { key = nil; playing = false; broadcast() }         // stops, nothing loaded
                }
            }
            if let s = queuedStart, t >= s.at { queuedStart = nil; start(s.key); note("queued song starts #\(inst)") }
            // The person.
            if key != nil, chance(dt / 45) {
                let roll = rnd(0, 1)
                if roll < 0.25, !playing, pos >= dur - 0.5 {
                    touch(dur - pos); note(String(format: "plays something (%.1f s left)", dur - pos)); start("S\(inst + 1)")
                } else if roll < 0.25 {
                    touch(dur - pos)
                    playing.toggle(); broadcast(); note(String(format: "%@ #%d (%.1f s left)", playing ? "resume" : "pause", inst, dur - pos))
                } else if roll < 0.65 {
                    let to = chance(0.6) ? max(0, dur - rnd(0.3, 25)) : rnd(0, max(0, dur - 9))
                    touch(dur - pos, dur - to)
                    if endedAt[inst] != nil { inst += 1; startedAt[inst] = t; replayOf[inst] = inst - 1 } // a finished song played again
                    pos = to
                    seeks[inst, default: []].append((t, dur - to))
                    if !unseenSeeks { broadcast() }
                    note(String(format: "seek #%d to %.1f/%.1f", inst, to, dur))
                } else if pos < dur - 9 {
                    touch(dur - pos); note(String(format: "skip #%d (%.1f s left)", inst, dur - pos)); start("S\(inst + 1)")
                }
            } else if key == nil || !playing, chance(dt / 20) {
                if key != nil { touch(dur - pos) }
                note(String(format: "plays something (#%d %.1f s left)", inst, dur - pos)); start("S\(inst + 1)")
            }
            if chance(dt / 60) {
                let was = queue
                if chance(0.7) { queue += 1 } else if queue > 0 { queue -= 1 }
                note("queue \(was) -> \(queue)")
                if was == 0, queue > 0 { queuedAt = t }
                if was > 0, queue == 0 { emptiedAt.append(t) }
                if (was > 0) != (queue > 0) { scheduleResync(); if queue > 0 { ask() } }  // watchingQueue changed
                advance()                                           // updateQueueTimer
            }
            // The app.
            while let i = notices.firstIndex(where: { $0 <= t }) { notices.remove(at: i); ask() }
            if let r = running {
                // The answer reflects the player halfway through the query.
                if answer == nil, t >= (r.start + r.done) / 2 { answer = (key, playing, pos, dur, t) }
                if t >= r.done, let a = answer {
                    running = nil
                    bKey = a.key; bPlaying = a.playing; bPos = a.pos; bDur = a.dur; bAt = a.at
                    scheduleResync()
                    advance() // nowPlayingChanged
                    if pendingAsk { pendingAsk = false; ask() }
                }
            }
            if t >= queueTick { advance() }
            if t >= resync { resync = never; ask() }
        }

        for (i, e) in endedAt where e < length - 4 && endedQueued[i] == true {
            res.ends += 1
            if credited[i] == nil, seeks[i, default: []].contains(where: { e - $0.at <= blindFor && $0.left <= blindFor }) || lateQueue.contains(i) || emptiedAt.contains(where: { $0 >= e && $0 - e <= 1.5 })
                || touches.contains(where: { $0.at >= e && $0.at - e <= 1.5 }) {
                res.blind += 1 // a seek (or the first queued song) landed in the last moment: it ended before anyone could see it
            } else if credited[i] == nil {
                res.missed += 1
                if res.examples.count < 6 {
                    res.examples.append("missed end of #\(i) (queue at end: \(endedQueued[i]!)):\n" + log.filter { l in Double(l.trimmingCharacters(in: .whitespaces).split(separator: " ")[0]).map { $0 > e - 45 && $0 < e + 4 } ?? false }.joined(separator: "\n"))
                }
            }
        }
    }
    return res
}

/// Runs both kinds of player; true when nothing went wrong.
@discardableResult
func runSimulations(sessions: Int = 2000, verbose: Bool = false) -> Bool {
    var ok = true
    for (unseen, seed) in [(false, UInt64(0xD1B54A32D192ED03)), (true, UInt64(0x9E3779B97F4A7C15))] {
        let r = simulate(sessions: sessions, seed: seed, unseenSeeks: unseen)
        print(String(format: "Simulated %d sessions (%@): %d song ends with songs queued: %d handed off ahead, %d late (worst %.1f s), %d after a stop; undetectable: %d seeks to the last %.1f s (or queue changed at that moment), %d touches in the last seconds; missed %d, cut short %d, false %d, double %d",
                     r.sessions, unseen ? "seeks not announced, like Music" : "seeks announced", r.ends, r.ahead, r.late, r.worstLate, r.resumed, r.blind, unseen ? QueueHandoff.resyncInterval(precise: false, watchingQueue: true) * 4 / 3 + 1.1 : 1.0, r.races,
                     r.missed, r.cutShort, r.falseFires, r.doubles))
        if r.bad > 0 { ok = false; if verbose { r.examples.forEach { print("---\n" + $0) } } }
    }
    return ok
}
