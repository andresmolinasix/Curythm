// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {NoOpV1Hook, V1_FLAGS} from "../mocks/NoOpV1Hook.sol";
import {HookMiner} from "./HookMiner.sol";

/// @title Fixtures — shared Uniswap v4 test harness (T0.3)
/// @notice Base for the hook (D), strategy (E) and integration (I1) tests. Deploys the PoolManager (from its artifact,
///         see Artifacts.sol), the v4 swap / modifyLiquidity test routers, a 6-decimal USDC mock, a mock oracle and a
///         hook mined at an address carrying the v1 flags; initializes the native-ETH/USDC dynamic-fee pool
///         (tickSpacing 60) and provides oracle, time and actor helpers.
/// @dev No `setUp`: inheritors call `deployAll()` (or the individual `deploy*` steps) from their own `setUp`.
///      Override `_hookInitCode()` to put a different hook (e.g. the real CuratedHook) behind the same pool.
///      Units follow src/interfaces/CuratedTypes.sol: price = USDC per ETH scaled 1e18; sqrtPriceX96 in pool
///      orientation (token0 = native ETH, 18 dec; token1 = USDC, 6 dec; raw units).
abstract contract Fixtures is Test {
    using PoolIdLibrary for PoolKey;

    // ------------------------------------------------------------------ constants
    int24 internal constant TICK_SPACING = 60;
    /// @dev ≈ 3,200 USDC per ETH in raw units (1e6 / 1e18); a multiple of 60. Same tick as test/Smoke.t.sol.
    int24 internal constant START_TICK = -195_600;
    /// @dev Range of the seed position: ±6,000 ticks (≈ ±45%) around START_TICK.
    int24 internal constant SEED_TICK_LOWER = START_TICK - 6000;
    int24 internal constant SEED_TICK_UPPER = START_TICK + 6000;
    /// @dev Seed liquidity ≈ 47 ETH + 150k USDC at START_TICK.
    uint128 internal constant SEED_LIQUIDITY = 1e16;
    /// @dev Swap price limits that never bind (same as v4-core's Deployers).
    uint160 internal constant MIN_PRICE_LIMIT = TickMath.MIN_SQRT_PRICE + 1;
    uint160 internal constant MAX_PRICE_LIMIT = TickMath.MAX_SQRT_PRICE - 1;
    /// @dev Funding for each labelled actor.
    uint256 internal constant ACTOR_ETH = 10_000 ether;
    uint256 internal constant ACTOR_USDC = 100_000_000e6;
    /// @dev Max CREATE2 salts tried when mining a hook address (6 flag bits ⇒ ~2^14 expected).
    uint256 internal constant HOOK_MINER_MAX_LOOP = 200_000;

    // ------------------------------------------------------------------ deployed state (reusable by inheritors)
    IPoolManager internal manager;
    PoolSwapTest internal swapRouter;
    PoolModifyLiquidityTest internal lpRouter;
    MockERC20 internal usdc;
    MockPriceOracle internal oracle;
    IHooks internal hook;
    PoolKey internal key;
    PoolId internal poolId;

    address internal alice;
    address internal bob;
    address internal lp;
    address internal keeper;
    address internal guardian;

    /// @dev Routers refund unspent native ETH to the caller; the test contract must accept it.
    receive() external payable virtual {}

    // ------------------------------------------------------------------ one-call setup
    /// @notice Deploys everything and seeds the pool: PoolManager + routers, USDC, oracle (at the pool price, now),
    ///         actors, the hook from `_hookInitCode()`, the ETH/USDC pool at START_TICK, and SEED_LIQUIDITY from `lp`.
    function deployAll() internal virtual {
        deployManagerAndRouters();
        deployUsdc();
        deployOracle();
        createActors();
        hook = IHooks(deployV1Hook(_hookInitCode()));
        initEthUsdcPool(hook, TickMath.getSqrtPriceAtTick(START_TICK));
        setOraclePrice(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)));
        addLiquidity(lp, SEED_TICK_LOWER, SEED_TICK_UPPER, int256(uint256(SEED_LIQUIDITY)), bytes32(0));
    }

    /// @notice Creation code + constructor args of the hook `deployAll` deploys. Default: NoOpV1Hook(manager).
    function _hookInitCode() internal view virtual returns (bytes memory) {
        return abi.encodePacked(type(NoOpV1Hook).creationCode, abi.encode(manager));
    }

    // ------------------------------------------------------------------ deployment steps
    /// @notice Deploys the PoolManager (owner = this test) from its 0.8.26 artifact and the two v4 test routers.
    function deployManagerAndRouters() internal virtual {
        manager = IPoolManager(deployCode("PoolManager.sol:PoolManager", abi.encode(address(this))));
        swapRouter = new PoolSwapTest(manager);
        lpRouter = new PoolModifyLiquidityTest(manager);
        vm.label(address(manager), "PoolManager");
        vm.label(address(swapRouter), "SwapRouter");
        vm.label(address(lpRouter), "ModifyLiquidityRouter");
    }

    /// @notice Deploys the 6-decimal USDC mock (token1 of the pool; native ETH is token0).
    function deployUsdc() internal virtual {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        vm.label(address(usdc), "USDC");
    }

    /// @notice Deploys the settable oracle mock (no state until a `setOracle*` helper is called).
    function deployOracle() internal virtual {
        oracle = new MockPriceOracle();
        vm.label(address(oracle), "Oracle");
    }

    /// @notice Mines a CREATE2 salt so the hook address carries exactly V1_FLAGS, then deploys `initCode` through
    ///         forge's deterministic CREATE2 factory (no assembly needed for arbitrary creation code).
    /// @param initCode Creation code concatenated with the ABI-encoded constructor arguments.
    /// @return deployed The hook address (asserted to equal the mined address).
    function deployV1Hook(bytes memory initCode) internal virtual returns (address deployed) {
        bytes32 salt;
        (deployed, salt) = HookMiner.find(CREATE2_FACTORY, V1_FLAGS, initCode, HOOK_MINER_MAX_LOOP);
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(salt, initCode));
        require(ok && deployed.code.length != 0, "Fixtures: hook deployment failed");
        vm.label(deployed, "Hook");
    }

    /// @notice Builds the ETH/USDC key (dynamic fee, tickSpacing 60) for `hooks_`, initializes it and stores it.
    function initEthUsdcPool(IHooks hooks_, uint160 sqrtPriceX96) internal virtual returns (PoolKey memory) {
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(usdc)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: TICK_SPACING,
            hooks: hooks_
        });
        poolId = key.toId();
        manager.initialize(key, sqrtPriceX96);
        return key;
    }

    // ------------------------------------------------------------------ actors
    /// @notice Creates the preset actors: alice, bob (swappers), lp, keeper, guardian.
    function createActors() internal virtual {
        alice = makeActor("alice");
        bob = makeActor("bob");
        lp = makeActor("lp");
        keeper = makeActor("keeper");
        guardian = makeActor("guardian");
    }

    /// @notice A labelled address funded with ACTOR_ETH and ACTOR_USDC that has approved both routers for USDC.
    /// @dev Requires `deployUsdc()` and `deployManagerAndRouters()` first.
    function makeActor(string memory name) internal virtual returns (address actor) {
        actor = makeAddr(name);
        vm.deal(actor, ACTOR_ETH);
        usdc.mint(actor, ACTOR_USDC);
        vm.startPrank(actor);
        usdc.approve(address(swapRouter), type(uint256).max);
        usdc.approve(address(lpRouter), type(uint256).max);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ liquidity and swaps
    /// @notice `actor` adds (delta > 0) or removes (delta < 0) liquidity on `key` through the router.
    /// @dev Sends the actor's whole ETH balance as msg.value; the router refunds what the pool didn't take.
    function addLiquidity(address actor, int24 tickLower, int24 tickUpper, int256 liquidityDelta, bytes32 salt)
        internal
        virtual
        returns (BalanceDelta delta)
    {
        ModifyLiquidityParams memory params = ModifyLiquidityParams({
            tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: liquidityDelta, salt: salt
        });
        uint256 value = liquidityDelta > 0 ? actor.balance : 0;
        vm.prank(actor);
        delta = lpRouter.modifyLiquidity{value: value}(key, params, "");
    }

    /// @notice `actor` swaps on `key` with no binding price limit.
    /// @param amountSpecified v4 convention: negative = exact input, positive = exact output.
    /// @dev For ETH input (zeroForOne) sends the exact input, or the actor's whole balance for exact output
    ///      (the router refunds the rest).
    function swap(address actor, bool zeroForOne, int256 amountSpecified) internal virtual returns (BalanceDelta) {
        return swap(actor, zeroForOne, amountSpecified, zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT, "");
    }

    /// @notice `actor` swaps on `key` with an explicit price limit and hook data.
    function swap(
        address actor,
        bool zeroForOne,
        int256 amountSpecified,
        uint160 sqrtPriceLimitX96,
        bytes memory hookData
    ) internal virtual returns (BalanceDelta delta) {
        uint256 value;
        if (zeroForOne) value = amountSpecified < 0 ? uint256(-amountSpecified) : actor.balance;
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne, amountSpecified: amountSpecified, sqrtPriceLimitX96: sqrtPriceLimitX96
        });
        vm.prank(actor);
        delta = swapRouter.swap{value: value}(
            key, params, PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), hookData
        );
    }

    // ------------------------------------------------------------------ oracle
    /// @notice Sets the oracle price (USDC/ETH, 1e18), the matching sqrtPriceX96 and timestamp = now.
    function setOraclePrice(uint256 priceWad) internal virtual {
        setOraclePriceAt(priceWad, vm.getBlockTimestamp());
    }

    /// @notice Sets the oracle price, the matching sqrtPriceX96 and an explicit observation timestamp.
    function setOraclePriceAt(uint256 priceWad, uint256 timestamp) internal virtual {
        oracle.setPrice(priceWad, timestamp);
        oracle.setSqrtPrice(priceToSqrtPriceX96(priceWad));
    }

    /// @notice Overrides only the oracle's sqrtPriceX96 (e.g. to desynchronise it from `price`).
    function setOracleSqrtPrice(uint256 sqrtPriceX96) internal virtual {
        oracle.setSqrtPrice(sqrtPriceX96);
    }

    /// @notice Records a last move (direction +1 / -1 / 0, size in bps) ending now.
    function setLastMove(int256 direction, uint256 sizeBps) internal virtual {
        oracle.setLastMove(vm.getBlockTimestamp(), direction, sizeBps);
    }

    /// @notice Records a last move ending at `timestamp`.
    function setLastMoveAt(uint256 timestamp, int256 direction, uint256 sizeBps) internal virtual {
        oracle.setLastMove(timestamp, direction, sizeBps);
    }

    /// @notice USDC/ETH price (1e18) → pool sqrtPriceX96 (raw units: price / 1e30, then sqrt · 2^96). Rounds down.
    function priceToSqrtPriceX96(uint256 priceWad) internal pure returns (uint160) {
        return uint160(Math.sqrt(Math.mulDiv(priceWad, 1 << 192, 1e30)));
    }

    /// @notice Pool sqrtPriceX96 → USDC/ETH price (1e18). Rounds down.
    function sqrtPriceX96ToPrice(uint160 sqrtPriceX96) internal pure returns (uint256) {
        return Math.mulDiv(uint256(sqrtPriceX96) * sqrtPriceX96, 1e30, 1 << 192);
    }

    // ------------------------------------------------------------------ gas measurement
    /// @notice Marks the call-out targets (oracle, trigger, RiskEngine) and all their storage slots cold, so a
    ///         measured swap pays the worst-case cold-access cost even if fixture helpers (e.g. `setOraclePrice`)
    ///         touched them earlier in the same transaction. Call it immediately before the measured swap.
    /// @dev Uses `vm.cool` (as test/gas/CallOutGas.t.sol does). Zero addresses are skipped, so lanes without one of
    ///      the three can pass address(0).
    ///      Scope: this project runs forge with `isolate = true` (confirmed in `forge config`), so every top-level call
    ///      from a test is its own transaction and starts cold; helper calls made before a measured swap cannot leave
    ///      the targets warm. `coolCallOuts` is for warm-ups WITHIN one call (e.g. a wrapper or callback that touches a
    ///      target and then performs the measured swap in the same transaction), or for runs with isolation off.
    function coolCallOuts(address oracle_, address trigger_, address risk_) internal virtual {
        if (oracle_ != address(0)) vm.cool(oracle_);
        if (trigger_ != address(0)) vm.cool(trigger_);
        if (risk_ != address(0)) vm.cool(risk_);
    }

    // ------------------------------------------------------------------ time
    /// @notice Advances block.timestamp by `dt` seconds (block number unchanged).
    function warpBy(uint256 dt) internal virtual {
        vm.warp(vm.getBlockTimestamp() + dt);
    }

    /// @notice Moves to the next block, `dt` seconds later.
    function nextBlock(uint256 dt) internal virtual {
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + dt);
    }
}
