// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapMath} from "@uniswap/v4-core/src/libraries/SwapMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LastMove, OracleState} from "../../src/interfaces/CuratedTypes.sol";
import {FeeOverrideV1Hook} from "../mocks/FeeOverrideV1Hook.sol";
import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";
import {MockToxicityTrigger} from "../mocks/MockToxicityTrigger.sol";
import {V1_FLAGS} from "../mocks/NoOpV1Hook.sol";
import {Fixtures} from "../utils/Fixtures.sol";

/// @notice T0.3 acceptance (swap through a v1-flag hook with an override fee, and the fee is actually charged)
///         plus tests for every Fixtures helper.
contract FixturesTest is Fixtures {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    uint256 internal constant Q128 = 1 << 128;
    uint24 internal constant NOOP_OVERRIDE_FEE = 3000; // NoOpV1Hook returns 3000 | OVERRIDE_FEE_FLAG

    function setUp() public {
        deployAll();
    }

    // ================================================================== acceptance
    /// @notice No-op v1 hook, dynamic-fee pool, swap: the 3000-pip override is charged. Proof: the pool's stored LP
    ///         fee is 0, yet feeGrowthGlobal0 rises by exactly the fee v4's SwapMath computes for 3000 pips.
    function test_smoke_swapChargesOverrideFee() public {
        (uint160 sqrtBefore,,, uint24 storedFee) = manager.getSlot0(poolId);
        assertEq(storedFee, 0, "dynamic-fee pool: stored LP fee is 0");
        (uint256 fg0Before, uint256 fg1Before) = manager.getFeeGrowthGlobals(poolId);
        uint128 liquidity = manager.getLiquidity(poolId);

        int256 amountIn = 1 ether;
        (uint160 sqrtNext,, uint256 expectedOut, uint256 feeAmount) =
            SwapMath.computeSwapStep(sqrtBefore, MIN_PRICE_LIMIT, liquidity, -amountIn, NOOP_OVERRIDE_FEE);

        uint256 aliceEth = alice.balance;
        BalanceDelta delta = swap(alice, true, -amountIn);

        (uint160 sqrtAfter,,, uint24 storedFeeAfter) = manager.getSlot0(poolId);
        (uint256 fg0After, uint256 fg1After) = manager.getFeeGrowthGlobals(poolId);

        assertEq(sqrtAfter, sqrtNext, "single swap step");
        assertEq(delta.amount0(), -amountIn, "exact input paid");
        assertEq(uint256(int256(delta.amount1())), expectedOut, "output matches SwapMath at 3000 pips");
        assertEq(alice.balance, aliceEth - uint256(amountIn), "ETH debited");
        assertEq(storedFeeAfter, 0, "override does not touch stored fee");
        assertGe(feeAmount, uint256(amountIn) * NOOP_OVERRIDE_FEE / 1e6, "fee >= 0.30% of input");
        assertEq(fg0After - fg0Before, Math.mulDiv(feeAmount, Q128, liquidity), "fee growth = 3000-pip fee");
        assertEq(fg1After, fg1Before, "no token1 fee on zeroForOne");
    }

    /// @notice Same proof for any override fee in [0, MAX_LP_FEE], through FeeOverrideV1Hook.
    function testFuzz_overrideFeeCharged(uint24 fee, uint256 amountIn, bool zeroForOne) public {
        fee = uint24(bound(fee, 0, LPFeeLibrary.MAX_LP_FEE));
        amountIn = zeroForOne ? bound(amountIn, 1e9, 10 ether) : bound(amountIn, 1e3, 30_000e6);
        FeeOverrideV1Hook feeHook = _poolWithFeeHook(fee);

        (uint160 sqrtBefore,,,) = manager.getSlot0(poolId);
        (uint256 fg0Before, uint256 fg1Before) = manager.getFeeGrowthGlobals(poolId);
        uint128 liquidity = manager.getLiquidity(poolId);
        uint160 limit = zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT;
        (uint160 sqrtNext,,, uint256 feeAmount) =
            SwapMath.computeSwapStep(sqrtBefore, limit, liquidity, -int256(amountIn), fee);

        swap(alice, zeroForOne, -int256(amountIn));

        (uint160 sqrtAfter,,, uint24 storedFee) = manager.getSlot0(poolId);
        (uint256 fg0After, uint256 fg1After) = manager.getFeeGrowthGlobals(poolId);
        uint256 expectedGrowth = Math.mulDiv(feeAmount, Q128, liquidity);

        assertEq(feeHook.fee(), fee);
        assertEq(storedFee, 0, "stored fee untouched");
        assertEq(sqrtAfter, sqrtNext, "single swap step");
        assertGe(feeAmount, Math.mulDiv(amountIn, fee, 1e6), "fee >= override share of input");
        assertEq(zeroForOne ? fg0After - fg0Before : fg1After - fg1Before, expectedGrowth, "input-side fee growth");
        assertEq(zeroForOne ? fg1After : fg0After, zeroForOne ? fg1Before : fg0Before, "output side untouched");
    }

    /// @notice Regression (local fuzz, 2026-12-03): args [3098, 1024, true] hit MemoryOOG when each run mined a hook for
    ///         its own fee-specific init code. Fixed in the test: the hook is mined once (fee 0), then `setFee`.
    function test_regression_overrideFeeMiningOOG_20261203() public {
        testFuzz_overrideFeeCharged(3098, 1024, true);
    }

    /// @notice An override above MAX_LP_FEE is rejected by the PoolManager.
    function test_overrideFee_aboveMax_reverts() public {
        _poolWithFeeHook(LPFeeLibrary.MAX_LP_FEE + 1);
        vm.expectRevert(abi.encodeWithSelector(LPFeeLibrary.LPFeeTooLarge.selector, LPFeeLibrary.MAX_LP_FEE + 1));
        swap(alice, true, -1 ether);
    }

    // ================================================================== deployment
    function test_deployAll_state() public view {
        assertGt(address(manager).code.length, 0, "PoolManager");
        assertGt(address(swapRouter).code.length, 0, "swap router");
        assertGt(address(lpRouter).code.length, 0, "modifyLiquidity router");
        assertEq(usdc.decimals(), 6, "USDC decimals");
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, V1_FLAGS, "hook address = v1 flags");

        assertEq(Currency.unwrap(key.currency0), address(0), "currency0 = native ETH");
        assertEq(Currency.unwrap(key.currency1), address(usdc), "currency1 = USDC");
        assertEq(key.fee, LPFeeLibrary.DYNAMIC_FEE_FLAG, "dynamic fee");
        assertEq(key.tickSpacing, 60, "tickSpacing");
        assertEq(address(key.hooks), address(hook), "hook in key");
        assertEq(PoolId.unwrap(poolId), PoolId.unwrap(key.toId()), "poolId");

        (uint160 sqrtPrice, int24 tick,,) = manager.getSlot0(poolId);
        assertEq(tick, START_TICK, "start tick");
        assertEq(sqrtPrice, TickMath.getSqrtPriceAtTick(START_TICK), "start sqrt price");
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY, "seed liquidity in range");
    }

    function test_deployV1Hook_minesFreshAddressEachTime() public {
        bytes memory initCode = abi.encodePacked(type(FeeOverrideV1Hook).creationCode, abi.encode(manager, 0));
        address first = deployV1Hook(initCode);
        address second = deployV1Hook(initCode);
        assertTrue(first != second, "occupied address skipped");
        assertEq(uint160(second) & Hooks.ALL_HOOK_MASK, V1_FLAGS, "second carries v1 flags");
    }

    function test_deployV1Hook_revertsWhenCreationFails() public {
        // Creation code that always reverts (PUSH0 PUSH0 REVERT): the factory call fails, the helper reverts.
        vm.expectRevert(bytes("Fixtures: hook deployment failed"));
        this.deployHookExternal(hex"5f5ffd");
    }

    function deployHookExternal(bytes memory initCode) external returns (address) {
        return deployV1Hook(initCode);
    }

    // ================================================================== oracle
    /// @notice Owner requirement: the oracle's sqrtPriceX96 and the pool's initial sqrtPrice agree within 1 tick.
    function test_oracleSqrtPrice_matchesPoolWithinOneTick() public view {
        OracleState memory s = oracle.read();
        (uint160 poolSqrt,,,) = manager.getSlot0(poolId);
        int24 oracleTick = TickMath.getTickAtSqrtPrice(uint160(s.sqrtPriceX96));
        int24 poolTick = TickMath.getTickAtSqrtPrice(poolSqrt);
        assertLe(_absDiff(oracleTick, poolTick), 1, "within one tick");
        assertEq(s.timestamp, vm.getBlockTimestamp(), "stamped now");
        assertApproxEqRel(s.price, 3200e18, 0.01e18, "about 3,200 USDC/ETH");
    }

    function test_setOraclePrice_setsPriceSqrtAndTimestamp() public {
        warpBy(100);
        setOraclePrice(2500e18);
        OracleState memory s = oracle.read();
        assertEq(s.price, 2500e18);
        assertEq(s.sqrtPriceX96, priceToSqrtPriceX96(2500e18));
        assertEq(s.timestamp, vm.getBlockTimestamp());
    }

    function test_setOraclePriceAt_and_setOracleSqrtPrice() public {
        setOraclePriceAt(4000e18, 77);
        setOracleSqrtPrice(123);
        OracleState memory s = oracle.read();
        assertEq(s.price, 4000e18);
        assertEq(s.timestamp, 77);
        assertEq(s.sqrtPriceX96, 123, "sqrt overridden independently");
    }

    function test_setLastMove() public {
        warpBy(5);
        setLastMove(-1, 12);
        LastMove memory m = oracle.read().lastMove;
        assertEq(m.timestamp, vm.getBlockTimestamp());
        assertEq(m.direction, -1);
        assertEq(m.sizeBps, 12);

        setLastMoveAt(3, 1, 7);
        m = oracle.read().lastMove;
        assertEq(m.timestamp, 3);
        assertEq(m.direction, 1);
        assertEq(m.sizeBps, 7);
    }

    function test_priceToSqrtPriceX96_knownValue() public pure {
        // 1 USDC/ETH = 1e6 raw / 1e18 raw = 1e-12 ⇒ sqrt = 1e-6 ⇒ sqrtPriceX96 = 2^96 / 1e6 (floored).
        assertEq(priceToSqrtPriceX96(1e18), uint160((uint256(1) << 96) / 1e6));
    }

    /// @notice price → sqrtPriceX96 → price round-trips to ≤ 1e-12 relative over [1, 1e6] USDC/ETH, and the sqrtPrice
    ///         lies in the tick TickMath assigns it.
    function testFuzz_priceSqrtRoundTrip(uint256 priceWad) public pure {
        priceWad = bound(priceWad, 1e18, 1e24); // 1 to 1,000,000 USDC/ETH
        _assertRoundTrip(priceWad);
        uint160 sqrtP = priceToSqrtPriceX96(priceWad);
        int24 tick = TickMath.getTickAtSqrtPrice(sqrtP);
        assertLe(TickMath.getSqrtPriceAtTick(tick), sqrtP);
        assertGt(TickMath.getSqrtPriceAtTick(tick + 1), sqrtP);
    }

    /// @notice Owner prices (USDC/ETH): rebalancing steps t0..t4 (.rebalancing.steps[i].P), the single-position
    ///         P / Pa / Pb (.single.inputs) from test/fixtures/vectors.json, plus 1,000 and 10,000.
    function _ownerPrices() internal view returns (uint256[10] memory prices) {
        string memory json = vm.readFile("test/fixtures/vectors.json");
        for (uint256 i; i < 5; ++i) {
            prices[i] = _jsonWad(json, string.concat(".rebalancing.steps[", vm.toString(i), "].P.wad"));
        }
        prices[5] = 1000e18;
        prices[6] = 10_000e18;
        prices[7] = _jsonWad(json, ".single.inputs.P.wad");
        prices[8] = _jsonWad(json, ".single.inputs.Pa.wad");
        prices[9] = _jsonWad(json, ".single.inputs.Pb.wad");
    }

    function test_ownerPrices_readFromVectors() public view {
        uint256[10] memory p = _ownerPrices();
        uint256[10] memory expected =
            [uint256(1677.35e18), 1690e18, 1705e18, 1705e18, 1670e18, 1000e18, 10_000e18, 3000e18, 2500e18, 3500e18];
        for (uint256 i; i < p.length; ++i) {
            assertEq(p[i], expected[i]);
        }
    }

    /// @notice price → sqrtPriceX96 → tick → price lands within one tick (1 bp) below the input, at every owner price.
    function test_priceConversion_ownerPrices_withinOneTick() public view {
        uint256[10] memory prices = _ownerPrices();
        for (uint256 i; i < prices.length; ++i) {
            uint160 sqrtP = priceToSqrtPriceX96(prices[i]);
            int24 tick = TickMath.getTickAtSqrtPrice(sqrtP);
            uint256 atTick = sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(tick));
            uint256 atNextTick = sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(tick + 1));
            assertLe(atTick, prices[i], "tick price <= input");
            assertGe(atNextTick, prices[i], "next tick price >= input");
            assertApproxEqRel(atTick, prices[i], 1e14, "within one tick (1 bp)");
        }
    }

    /// @notice price → sqrtPriceX96 → price, relative error ≤ 1e-12, at every owner price.
    function test_priceConversion_ownerPrices_roundTrip() public view {
        uint256[10] memory prices = _ownerPrices();
        for (uint256 i; i < prices.length; ++i) {
            _assertRoundTrip(prices[i]);
        }
    }

    /// @dev Exact integer form of |p - back| / p <= 1e-12 (no rounding in the tolerance itself); both directions round
    ///      down, so back <= p.
    function _assertRoundTrip(uint256 priceWad) internal pure {
        uint256 back = sqrtPriceX96ToPrice(priceToSqrtPriceX96(priceWad));
        assertLe(back, priceWad, "both directions round down");
        assertLe((priceWad - back) * 1e12, priceWad, "relative error <= 1e-12");
    }

    function _jsonWad(string memory json, string memory path) internal pure returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, path));
    }

    // ================================================================== gas measurement
    /// @notice After a warm call, `coolCallOuts` makes the repeat cost exactly what the first cold call cost.
    /// @dev forge runs tests with `isolate = true`: each top-level call from the test is its own transaction and starts
    ///      cold. Warm state only exists inside one call, so WarmCoolMeter measures all three targets, calls back
    ///      into this test (`coolTargets`, which runs `coolCallOuts`) and measures again, all in one transaction.
    function test_gas_coolCallOuts_restoresColdCost() public {
        (address[] memory targets, bytes[] memory calls) = _callOutTargets();
        WarmCoolMeter meter = new WarmCoolMeter();

        (uint256[] memory first, uint256[] memory warm) = meter.measureTwice(targets, calls, false);
        (uint256[] memory cold, uint256[] memory cooled) = meter.measureTwice(targets, calls, true);
        for (uint256 i; i < targets.length; ++i) {
            assertEq(cold[i], first[i], "first call in a transaction is cold");
            assertLt(warm[i], first[i], "repeat without cooling is warm");
            assertEq(cooled[i], cold[i], "cooled repeat = first cold call");
        }
    }

    /// @notice address(0) entries are skipped: nothing is cooled and the repeat stays warm.
    function test_gas_coolCallOuts_skipsZeroAddresses() public {
        (address[] memory targets, bytes[] memory calls) = _callOutTargets();
        _coolNothing = true;
        WarmCoolMeter meter = new WarmCoolMeter();
        (uint256[] memory first, uint256[] memory second) = meter.measureTwice(targets, calls, true);
        for (uint256 i; i < targets.length; ++i) {
            assertLt(second[i], first[i], "still warm");
        }
    }

    address[] internal _coolTargets;
    bool internal _coolNothing;

    /// @dev Callback for WarmCoolMeter, inside its transaction.
    function coolTargets() external {
        if (_coolNothing) coolCallOuts(address(0), address(0), address(0));
        else coolCallOuts(_coolTargets[0], _coolTargets[1], _coolTargets[2]);
    }

    function _callOutTargets() internal returns (address[] memory targets, bytes[] memory calls) {
        MockToxicityTrigger trigger = new MockToxicityTrigger();
        MockRiskEngine risk = new MockRiskEngine();
        setOraclePrice(3000e18);
        trigger.setMultiplier(2e18);
        risk.setDeltaBook(1);
        targets = new address[](3);
        (targets[0], targets[1], targets[2]) = (address(oracle), address(trigger), address(risk));
        _coolTargets = targets;
        calls = new bytes[](3);
        calls[0] = abi.encodeCall(oracle.read, ());
        calls[1] = abi.encodeCall(trigger.multiplier, (true, -1, 0, oracle.read()));
        calls[2] = abi.encodeCall(risk.riskState, ());
    }

    // ================================================================== time
    function test_warpBy() public {
        uint256 t0 = vm.getBlockTimestamp();
        uint256 n0 = vm.getBlockNumber();
        warpBy(2);
        assertEq(vm.getBlockTimestamp(), t0 + 2);
        assertEq(vm.getBlockNumber(), n0, "same block");
    }

    function test_nextBlock() public {
        uint256 t0 = vm.getBlockTimestamp();
        uint256 n0 = vm.getBlockNumber();
        nextBlock(1);
        assertEq(vm.getBlockTimestamp(), t0 + 1);
        assertEq(vm.getBlockNumber(), n0 + 1);
    }

    /// @notice Oracle staleness follows the warp helpers.
    function test_warp_makesOracleStale() public {
        assertFalse(oracle.isStale(2));
        warpBy(3);
        assertTrue(oracle.isStale(2));
    }

    // ================================================================== actors
    function test_actors_labelledFundedApproved() public view {
        address[5] memory actors = [alice, bob, lp, keeper, guardian];
        string[5] memory names = ["alice", "bob", "lp", "keeper", "guardian"];
        for (uint256 i; i < actors.length; ++i) {
            assertEq(vm.getLabel(actors[i]), names[i], "label");
            assertEq(usdc.allowance(actors[i], address(swapRouter)), type(uint256).max, "swap approval");
            assertEq(usdc.allowance(actors[i], address(lpRouter)), type(uint256).max, "lp approval");
            if (actors[i] != lp) {
                assertEq(actors[i].balance, ACTOR_ETH, "ETH");
                assertEq(usdc.balanceOf(actors[i]), ACTOR_USDC, "USDC");
            }
        }
    }

    function test_makeActor_custom() public {
        address carol = makeActor("carol");
        assertEq(vm.getLabel(carol), "carol");
        assertEq(carol.balance, ACTOR_ETH);
        assertEq(usdc.balanceOf(carol), ACTOR_USDC);
    }

    // ================================================================== liquidity and swaps
    function test_addLiquidity_refundsUnusedEth_and_remove() public {
        uint256 eth0 = bob.balance;
        uint256 usdc0 = usdc.balanceOf(bob);
        BalanceDelta added = addLiquidity(bob, SEED_TICK_LOWER, SEED_TICK_UPPER, 1e15, bytes32(uint256(1)));
        assertLt(added.amount0(), 0, "paid ETH");
        assertLt(added.amount1(), 0, "paid USDC");
        assertEq(bob.balance, eth0 - uint256(int256(-added.amount0())), "only the pool's share of ETH kept");
        assertEq(usdc.balanceOf(bob), usdc0 - uint256(int256(-added.amount1())));
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY + 1e15);

        BalanceDelta removed = addLiquidity(bob, SEED_TICK_LOWER, SEED_TICK_UPPER, -1e15, bytes32(uint256(1)));
        assertGt(removed.amount0(), 0, "ETH back");
        assertGt(removed.amount1(), 0, "USDC back");
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY);
    }

    function test_swap_oneForZero_exactIn() public {
        uint256 eth0 = bob.balance;
        BalanceDelta d = swap(bob, false, -3000e6);
        assertEq(d.amount1(), -3000e6, "USDC in");
        assertGt(d.amount0(), 0, "ETH out");
        assertEq(bob.balance, eth0 + uint256(int256(d.amount0())));
        assertEq(usdc.balanceOf(bob), ACTOR_USDC - 3000e6);
    }

    function test_swap_zeroForOne_exactOut_refundsEth() public {
        uint256 eth0 = bob.balance;
        BalanceDelta d = swap(bob, true, 1000e6);
        assertEq(d.amount1(), 1000e6, "exact USDC out");
        assertLt(d.amount0(), 0, "ETH in");
        assertEq(bob.balance, eth0 - uint256(int256(-d.amount0())), "unspent ETH refunded");
        assertEq(address(swapRouter).balance, 0, "router keeps nothing");
    }

    function test_swap_oneForZero_exactOut() public {
        BalanceDelta d = swap(bob, false, 0.5 ether);
        assertEq(d.amount0(), 0.5 ether, "exact ETH out");
        assertLt(d.amount1(), 0, "USDC in");
    }

    function test_swap_priceLimit_and_hookData() public {
        (uint160 sqrtBefore,,,) = manager.getSlot0(poolId);
        uint160 limit = sqrtBefore - sqrtBefore / 10_000; // ~2 bps down
        swap(alice, true, -1000 ether, limit, hex"1234");
        (uint160 sqrtAfter,,,) = manager.getSlot0(poolId);
        assertEq(sqrtAfter, limit, "stopped at the limit");
    }

    function test_receive_acceptsEth() public {
        (bool ok,) = address(this).call{value: 1}("");
        assertTrue(ok);
    }

    // ================================================================== helpers
    /// @dev Re-points the fixture at a fresh pool (same currencies) behind a FeeOverrideV1Hook charging `fee`, seeded.
    function _poolWithFeeHook(uint24 fee) internal returns (FeeOverrideV1Hook feeHook) {
        // Constant init code (fee 0) so every fuzz run mines the same salt; the fee is then set in storage.
        bytes memory initCode = abi.encodePacked(type(FeeOverrideV1Hook).creationCode, abi.encode(manager, uint24(0)));
        feeHook = FeeOverrideV1Hook(deployV1Hook(initCode));
        feeHook.setFee(fee);
        initEthUsdcPool(IHooks(address(feeHook)), TickMath.getSqrtPriceAtTick(START_TICK));
        addLiquidity(lp, SEED_TICK_LOWER, SEED_TICK_UPPER, int256(uint256(SEED_LIQUIDITY)), bytes32(0));
    }

    function _absDiff(int24 a, int24 b) internal pure returns (uint256) {
        return a > b ? uint256(int256(a - b)) : uint256(int256(b - a));
    }
}

/// @dev Measures each target twice inside one transaction, optionally calling back `coolTargets()` on the caller in
///      between. Each measurement runs in its own frame (`this.measureOne`) so memory expansion doesn't skew it.
contract WarmCoolMeter {
    function measureTwice(address[] calldata targets, bytes[] calldata calls, bool coolBetween)
        external
        returns (uint256[] memory first, uint256[] memory second)
    {
        first = new uint256[](targets.length);
        second = new uint256[](targets.length);
        for (uint256 i; i < targets.length; ++i) {
            first[i] = this.measureOne(targets[i], calls[i]);
        }
        if (coolBetween) FixturesTest(payable(msg.sender)).coolTargets();
        for (uint256 i; i < targets.length; ++i) {
            second[i] = this.measureOne(targets[i], calls[i]);
        }
    }

    function measureOne(address target, bytes calldata data) external view returns (uint256 used) {
        uint256 g = gasleft();
        (bool ok,) = target.staticcall(data);
        used = g - gasleft();
        require(ok, "WarmCoolMeter: call failed");
    }
}
