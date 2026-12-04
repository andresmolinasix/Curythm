// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ReplayHarness} from "./ReplayHarness.sol";

/// @title Replay runs (H2) over the chunks prepared by `bash replay/ci_replay.sh [latency]`
/// @notice CI hour: G1's hour of 2026-11-21 (06:00:01–07:00:01 UTC, Saturday), 604 events at latency 1 s, regenerated
///         from the committed bars and swaps at the keeper latency `REPLAY_LATENCY_S` (default 1; 0 and 2 supported).
///         Full day: 2026-09-22 (calm fixture day), 1,690 events, committed at latency 1 s (runs at any
///         REPLAY_LATENCY_S; its own latency is read from the committed manifest).
///         Results: replay/out/results/<run>/{results.jsonl, summary.json}.
contract ReplayRunsTest is ReplayHarness {
    uint256 internal constant CI_HOUR_SWAPS = 176;
    uint256 internal constant DAY_EVENTS = 1690;
    uint256 internal constant DAY_SWAPS = 965;

    function _latency() internal view returns (uint256 l) {
        l = vm.envOr("REPLAY_LATENCY_S", uint256(1));
        require(l <= 2, "REPLAY_LATENCY_S must be 0, 1 or 2");
    }

    function _ciHourDir(uint256 l) internal pure returns (string memory) {
        return string.concat("replay/out/ci-hour-l", vm.toString(l));
    }

    /// @dev The latency the chunks were exported with, from the exporter's manifest next to them.
    function _manifestLatency(string memory manifestPath) internal view returns (uint256) {
        return vm.parseJsonUint(vm.readFile(manifestPath), ".settings.latency_s");
    }

    function _ciHourConfig(string memory model) internal view returns (ReplayConfig memory c) {
        uint256 l = _latency();
        c = defaultReplayConfig(string.concat("ci-hour-l", vm.toString(l), "-", model));
        c.latencyS = l;
        assertEq(
            _manifestLatency(string.concat(_ciHourDir(l), "/manifest-2026-11-21_2026-11-21.json")),
            l,
            "chunks exported at another latency"
        );
    }

    function _replayCiHour(ReplayConfig memory c) internal {
        deployReplay(c);
        replayChunks(string.concat(_ciHourDir(c.latencyS), "/chunks-2026-11-21"));
        _assertConsistent(CI_HOUR_SWAPS);
    }

    function _assertConsistent(uint256 swaps) internal view {
        assertEq(stats.swapsSeen, swaps, "swaps seen");
        assertEq(stats.events, stats.updates + stats.swapsSeen, "events");
        assertEq(stats.updatesAccepted + stats.updatesRejected + stats.updatesHeld, stats.updates, "updates");
        assertEq(stats.swapsWarmup, 1, "one warm-up swap");
        assertEq(stats.swapsReplayed + stats.swapsSkipped + stats.swapsFailed + stats.swapsWarmup, swaps, "swaps");
        assertEq(stats.swapsFailed, 0, "no swap reverted");
        assertEq(stats.protocolFeeUnresolved, 0, "every event fee maps to a protocol fee");
    }

    /// @notice Default model (anchored, TimeWindowTrigger §12). Owner check: the hour has flagged swaps after both
    ///         up-moves (ETH buys) and down-moves (ETH sells).
    function test_replay_ciHour_anchored() public {
        _replayCiHour(_ciHourConfig("anchored"));
        assertGt(stats.flaggedUp, 0, "no flagged swap after an up-move");
        assertGt(stats.flaggedDown, 0, "no flagged swap after a down-move");
        assertGt(stats.updatesAccepted, 0);
    }

    function test_replay_ciHour_freeRunning() public {
        ReplayConfig memory c = _ciHourConfig("free");
        c.anchored = false;
        _replayCiHour(c);
    }

    /// @notice CompositeTrigger with only the TimeWindow rule (Gap off: no pre-registered δ) flags exactly the swaps
    ///         TimeWindowTrigger flags, so it reproduces the default run's counts.
    function test_replay_ciHour_compositeGapOff() public {
        ReplayConfig memory c = _ciHourConfig("composite");
        c.composite = true;
        _replayCiHour(c);
        assertGt(stats.flaggedUp, 0);
        assertGt(stats.flaggedDown, 0);
        string memory s = vm.readFile(string.concat(outDir, "/summary.json"));
        assertFalse(vm.parseJsonBool(s, ".exploratory"));
    }

    /// @notice An opted-in δ is labelled exploratory in the run name and the summary.
    function test_replay_ciHour_compositeGapExploratory() public {
        ReplayConfig memory c = _ciHourConfig("composite-gap100");
        c.composite = true;
        c.gapOptIn = true;
        c.exploratoryGapDeltaPips = 100;
        _replayCiHour(c);
        string memory s = vm.readFile(string.concat(outDir, "/summary.json"));
        assertTrue(vm.parseJsonBool(s, ".exploratory"));
        assertEq(vm.parseJsonInt(s, ".gapDeltaPips"), 100);
        assertEq(cfg.label, string.concat("ci-hour-l", vm.toString(c.latencyS), "-composite-gap100-exploratory"));
    }

    /// @notice Acceptance (BACKLOG H2): one full day in CI-sized time. 2026-09-22 is committed at latency 1 s.
    function test_replay_day_20260922() public {
        string memory dir = "replay/out/day-2026-09-22";
        assertEq(_manifestLatency("test/fixtures/replay/manifest-2026-09-22.json"), 1);
        ReplayConfig memory c = defaultReplayConfig("day-2026-09-22-l1-anchored");
        deployReplay(c);
        replayChunks(string.concat(dir, "/chunks-2026-09-22"));
        assertEq(stats.events, DAY_EVENTS, "events");
        _assertConsistent(DAY_SWAPS);
    }
}
