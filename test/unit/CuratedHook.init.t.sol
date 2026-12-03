// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapMath} from "@uniswap/v4-core/src/libraries/SwapMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {FEE_REASON_BASE, HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {V1_FLAGS} from "../mocks/NoOpV1Hook.sol";
import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";
import {HookMiner} from "../utils/HookMiner.sol";

/// @notice D1: CuratedHook construction, v1 permissions and pool initialization checks (owner decision 2026-12-03:
///         admin-only init, full PoolKey match, registered strategy, one pool).
contract CuratedHookInitTest is CuratedHookFixtures {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    uint160 internal startSqrtPrice;

    function setUp() public {
        deployCuratedHookStack();
        startSqrtPrice = TickMath.getSqrtPriceAtTick(START_TICK);
    }

    // ================================================================== construction and permissions

    function test_permissions_exactlyV1() public view {
        Hooks.Permissions memory p = curatedHook.getHookPermissions();
        assertTrue(p.beforeInitialize && p.afterInitialize && p.beforeAddLiquidity && p.beforeRemoveLiquidity);
        assertTrue(p.beforeSwap && p.afterSwap);
        assertFalse(p.afterAddLiquidity || p.afterRemoveLiquidity || p.beforeDonate || p.afterDonate);
        assertFalse(p.beforeSwapReturnDelta || p.afterSwapReturnDelta);
        assertFalse(p.afterAddLiquidityReturnDelta || p.afterRemoveLiquidityReturnDelta);
        assertEq(uint160(address(curatedHook)) & Hooks.ALL_HOOK_MASK, V1_FLAGS, "address encodes v1 flags");
    }

    function test_constructor_state() public view {
        assertEq(address(curatedHook.poolManager()), address(manager));
        assertEq(Currency.unwrap(curatedHook.usdc()), address(usdc));
        assertEq(address(curatedHook.oracle()), address(oracle));
        assertEq(address(curatedHook.trigger()), address(mockTrigger));
        assertEq(address(curatedHook.riskEngine()), address(mockRisk));
        assertEq(abi.encode(curatedHook.config()), abi.encode(defaultHookConfig()));
        assertTrue(curatedHook.hasRole(curatedHook.DEFAULT_ADMIN_ROLE(), address(this)), "admin");
        assertEq(curatedHook.strategyManager(), address(0), "no strategy yet");
        assertFalse(curatedHook.surchargePaused());
        assertEq(PoolId.unwrap(curatedHook.poolId()), bytes32(0), "no pool yet");
    }

    function test_constructor_rejectsZeroAddresses() public {
        HookConfig memory c = defaultHookConfig();
        Currency u = Currency.wrap(address(usdc));
        IPriceOracle o = IPriceOracle(address(oracle));
        IToxicityTrigger t = IToxicityTrigger(address(mockTrigger));
        IRiskEngine r = IRiskEngine(address(mockRisk));
        _expectConstructorRevert(abi.encode(manager, address(0), u, o, t, r, c));
        _expectConstructorRevert(abi.encode(manager, address(this), Currency.wrap(address(0)), o, t, r, c));
        _expectConstructorRevert(abi.encode(manager, address(this), u, IPriceOracle(address(0)), t, r, c));
        _expectConstructorRevert(abi.encode(manager, address(this), u, o, IToxicityTrigger(address(0)), r, c));
        _expectConstructorRevert(abi.encode(manager, address(this), u, o, t, IRiskEngine(address(0)), c));
    }

    function test_constructor_rejectsInvalidConfig() public {
        Currency u = Currency.wrap(address(usdc));
        IPriceOracle o = IPriceOracle(address(oracle));
        IToxicityTrigger t = IToxicityTrigger(address(mockTrigger));
        IRiskEngine r = IRiskEngine(address(mockRisk));

        HookConfig memory c = defaultHookConfig();
        c.minFee = c.baseFee + 1; // minFee > baseFee
        _expectConstructorRevert(abi.encode(manager, address(this), u, o, t, r, c));

        c = defaultHookConfig();
        c.oracleAlertAge = c.maxOracleAge; // alert age must be strictly below the hard max
        _expectConstructorRevert(abi.encode(manager, address(this), u, o, t, r, c));
    }

    // ================================================================== conforming pool

    function test_initialize_conformingPool_bindsKey() public {
        curatedHook.registerStrategyManager(address(strategy));
        PoolKey memory k = _conformingKey();

        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.PoolBound(k.toId());
        int24 tick = manager.initialize(k, startSqrtPrice);

        assertEq(tick, START_TICK);
        assertEq(PoolId.unwrap(curatedHook.poolId()), PoolId.unwrap(k.toId()), "poolId");
        assertEq(abi.encode(curatedHook.poolKey()), abi.encode(k), "poolKey");
        (uint160 sqrtP,,, uint24 lpFee) = manager.getSlot0(k.toId());
        assertEq(sqrtP, startSqrtPrice);
        assertEq(lpFee, 0, "dynamic-fee pool starts at 0");
    }

    /// @notice Acceptance through the full fixture: deployAll() initializes and seeds the pool; a swap goes through the
    ///         D1 stub at exactly the base fee (3000 pips, override flag), stored LP fee untouched.
    function test_deployAll_swapAtBaseFee() public {
        deployAll(); // the full CuratedHookFixtures path (fresh stack; setUp's copy is unused here)

        (uint24 qFee, uint256 qM, uint8 qReason) = curatedHook.quoteFee(true, -1 ether);
        assertEq(qFee, 3000);
        assertEq(qM, 1e18);
        assertEq(qReason, FEE_REASON_BASE);

        uint128 liquidity = manager.getLiquidity(poolId);
        (uint256 fg0Before,) = manager.getFeeGrowthGlobals(poolId);
        (,,, uint256 feeAmount) = SwapMath.computeSwapStep(startSqrtPrice, MIN_PRICE_LIMIT, liquidity, -1 ether, 3000);
        swap(alice, true, -1 ether);
        (uint256 fg0After,) = manager.getFeeGrowthGlobals(poolId);
        (,,, uint24 storedFee) = manager.getSlot0(poolId);

        assertEq(fg0After - fg0Before, Math.mulDiv(feeAmount, 1 << 128, liquidity), "charged the 3000-pip base fee");
        assertEq(storedFee, 0, "override, not stored");
    }

    /// @notice D1 stubs: liquidity add and remove pass through (D2 adds the StrategyManager gate).
    function test_liquidityStubs_addAndRemove() public {
        deployAllAfterStack();
        addLiquidity(bob, SEED_TICK_LOWER, SEED_TICK_UPPER, 1e15, bytes32(uint256(7)));
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY + 1e15);
        addLiquidity(bob, SEED_TICK_LOWER, SEED_TICK_UPPER, -1e15, bytes32(uint256(7)));
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY);
    }

    // ================================================================== non-conforming pools

    function testFuzz_initialize_anyStaticFee_reverts(uint24 fee) public {
        fee = uint24(bound(fee, 0, LPFeeLibrary.MAX_LP_FEE));
        curatedHook.registerStrategyManager(address(strategy));
        PoolKey memory k = _conformingKey();
        k.fee = fee;
        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__NotDynamicFee.selector, fee));
        manager.initialize(k, startSqrtPrice);
    }

    function testFuzz_initialize_wrongTickSpacing_reverts(int24 spacing) public {
        spacing = int24(bound(spacing, TickMath.MIN_TICK_SPACING, TickMath.MAX_TICK_SPACING));
        vm.assume(spacing != 60);
        curatedHook.registerStrategyManager(address(strategy));
        PoolKey memory k = _conformingKey();
        k.tickSpacing = spacing;
        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__InvalidTickSpacing.selector, spacing));
        manager.initialize(k, startSqrtPrice);
    }

    function test_initialize_noStrategy_reverts() public {
        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__StrategyNotRegistered.selector));
        manager.initialize(_conformingKey(), startSqrtPrice);
    }

    function test_beforeInitialize_onlyPoolManager() public {
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        curatedHook.beforeInitialize(address(this), _conformingKey(), startSqrtPrice);
    }

    // ================================================================== admin-only init (threat model T25)
    // Admin = whoever holds DEFAULT_ADMIN_ROLE at the time (owner decision 2026-12-03).

    function test_init_revertsForNonAdmin() public {
        curatedHook.registerStrategyManager(address(strategy));
        _expectInitRevert(_unauthorized(alice));
        vm.prank(alice);
        manager.initialize(_conformingKey(), startSqrtPrice);
    }

    /// @notice (a) After the handover to the timelock, the deployer can no longer initialize.
    function test_init_revertsForDeployerAfterHandover() public {
        curatedHook.registerStrategyManager(address(strategy));
        _handOverTo(TIMELOCK);
        _expectInitRevert(_unauthorized(address(this)));
        manager.initialize(_conformingKey(), startSqrtPrice);
        assertEq(PoolId.unwrap(curatedHook.poolId()), bytes32(0), "still unbound");
    }

    /// @notice (b) The timelock, as the new admin, may initialize a hook that isn't bound yet (recovery path).
    function test_init_timelockCanInitUnboundHook() public {
        curatedHook.registerStrategyManager(address(strategy));
        _handOverTo(TIMELOCK);
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.PoolBound(_conformingKey().toId());
        vm.prank(TIMELOCK);
        manager.initialize(_conformingKey(), startSqrtPrice);
        assertEq(PoolId.unwrap(curatedHook.poolId()), PoolId.unwrap(_conformingKey().toId()));
    }

    /// @notice (c) After binding, every initialize reverts: the deployer (still admin), the timelock (admin after the
    ///         handover) and anyone else. The hook's check runs before the PoolManager's PoolAlreadyInitialized.
    function test_init_revertsAfterBound_forEveryoneInclTimelock() public {
        curatedHook.registerStrategyManager(address(strategy));
        manager.initialize(_conformingKey(), startSqrtPrice);
        uint160 otherPrice = TickMath.getSqrtPriceAtTick(START_TICK + 600);

        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__PoolAlreadyBound.selector));
        manager.initialize(_conformingKey(), otherPrice); // deployer, still admin

        curatedHook.grantRole(curatedHook.DEFAULT_ADMIN_ROLE(), TIMELOCK);
        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__PoolAlreadyBound.selector));
        vm.prank(TIMELOCK);
        manager.initialize(_conformingKey(), otherPrice);

        curatedHook.renounceRole(curatedHook.DEFAULT_ADMIN_ROLE(), address(this));
        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__PoolAlreadyBound.selector));
        vm.prank(TIMELOCK);
        manager.initialize(_conformingKey(), otherPrice); // timelock as sole admin

        _expectInitRevert(_unauthorized(alice));
        vm.prank(alice);
        manager.initialize(_conformingKey(), otherPrice);
    }

    /// @notice Each wrong PoolKey field on its own, by the admin with a registered strategy: static fee, currency0,
    ///         currency1, tickSpacing (below, near and above 60) and hooks. The PoolManager only ever calls the hook
    ///         named in the key, so the hooks field is checked by calling the callback as the PoolManager.
    function test_init_revertsForEachWrongKeyField() public {
        curatedHook.registerStrategyManager(address(strategy));
        bytes memory outOfBounds = abi.encodeWithSelector(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);

        PoolKey memory k = _conformingKey();
        k.fee = 3000;
        _expectInitRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__NotDynamicFee.selector, uint24(3000)));
        manager.initialize(k, startSqrtPrice);

        k = _conformingKey();
        k.currency0 = Currency.wrap(address(1)); // still sorted below USDC
        _expectInitRevert(outOfBounds);
        manager.initialize(k, startSqrtPrice);

        k = _conformingKey();
        k.currency1 = Currency.wrap(makeAddr("notUsdc"));
        _expectInitRevert(outOfBounds);
        manager.initialize(k, startSqrtPrice);

        int24[4] memory spacings = [int24(1), 10, 59, 200];
        for (uint256 i; i < spacings.length; ++i) {
            k = _conformingKey();
            k.tickSpacing = spacings[i];
            _expectInitRevert(
                abi.encodeWithSelector(ICuratedHook.CuratedHook__InvalidTickSpacing.selector, spacings[i])
            );
            manager.initialize(k, startSqrtPrice);
        }

        k = _conformingKey();
        k.hooks = IHooks(makeAddr("otherHook"));
        vm.prank(address(manager));
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.beforeInitialize(address(this), k, startSqrtPrice);

        assertEq(PoolId.unwrap(curatedHook.poolId()), bytes32(0), "nothing bound");
    }

    // ================================================================== helpers

    /// @dev The rest of CuratedHookFixtures.deployAll after `deployCuratedHookStack()` (already run in setUp).
    function deployAllAfterStack() internal {
        curatedHook.registerStrategyManager(address(strategy));
        initEthUsdcPool(hook, startSqrtPrice);
        addLiquidity(lp, SEED_TICK_LOWER, SEED_TICK_UPPER, int256(uint256(SEED_LIQUIDITY)), bytes32(0));
    }

    address internal constant TIMELOCK = address(0x71e10c);

    /// @dev S1 handover: grant DEFAULT_ADMIN_ROLE to the timelock, then the deployer (this test) renounces it.
    function _handOverTo(address timelock) internal {
        bytes32 admin = curatedHook.DEFAULT_ADMIN_ROLE();
        curatedHook.grantRole(admin, timelock);
        curatedHook.renounceRole(admin, address(this));
    }

    function _unauthorized(address account) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            IAccessControl.AccessControlUnauthorizedAccount.selector, account, curatedHook.DEFAULT_ADMIN_ROLE()
        );
    }

    function _conformingKey() internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(usdc)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(curatedHook))
        });
    }

    /// @dev v4 wraps hook reverts: WrappedError(hook, IHooks.beforeInitialize.selector, reason, HookCallFailed()).
    function _expectInitRevert(bytes memory reason) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(curatedHook),
                IHooks.beforeInitialize.selector,
                reason,
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
    }

    /// @dev Mines a v1-flag address for these constructor args and expects the constructor to revert with
    ///      CuratedHook__ParameterOutOfBounds (BaseHook's address check passes, so the revert is ours).
    function _expectConstructorRevert(bytes memory args) internal {
        bytes memory initCode = abi.encodePacked(type(CuratedHook).creationCode, args);
        (, bytes32 salt) = HookMiner.find(address(this), V1_FLAGS, initCode, HOOK_MINER_MAX_LOOP);
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        this.deployWithSalt(salt, args);
    }

    /// @dev `new` needs typed constructor args, so they are passed encoded and decoded here.
    function deployWithSalt(bytes32 salt, bytes calldata args) external returns (address) {
        (
            IPoolManager pm,
            address admin,
            Currency u,
            IPriceOracle o,
            IToxicityTrigger t,
            IRiskEngine r,
            HookConfig memory c
        ) = abi.decode(args, (IPoolManager, address, Currency, IPriceOracle, IToxicityTrigger, IRiskEngine, HookConfig));
        return address(new CuratedHook{salt: salt}(pm, admin, u, o, t, r, c));
    }
}
