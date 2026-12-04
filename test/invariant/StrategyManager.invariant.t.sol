// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {Position, RecentreParams} from "../../src/interfaces/CuratedTypes.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {MockSwapAdapter} from "../mocks/MockSwapAdapter.sol";
import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";
import {StrategyManagerHarness} from "../utils/StrategyManagerHarness.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @dev Drives the strategy through adds, removes, vault deposits/withdrawals, third-party swaps, oracle moves and
///      direct token donations; E2 adds keeper re-centres (oracle jumps up to ±30 %, external swaps at the oracle
///      price through a MockSwapAdapter) and `pokeEdge`. Reverting actions (guard, bounds, interval) are allowed
///      (fail_on_revert = false).
contract StrategyManagerHandler is Test {
    using StateLibrary for IPoolManager;

    StrategyManagerHarness public sm;
    IPoolManager public manager;
    PoolSwapTest public router;
    MockERC20 public usdc;
    MockPriceOracle public oracle;
    PoolKey internal _key;
    address public vault;
    int24 public lower;
    int24 public upper;

    uint256 public donatedUsdc;
    uint256 public donatedEth;

    MockSwapAdapter public adapter;
    address public keeper;
    uint256 public recentres;
    /// @dev Smallest gap seen between two successful re-centres (type(uint256).max until two happened).
    uint256 public minGapSeen = type(uint256).max;
    uint256 internal _lastRecentreAt;

    constructor(
        StrategyManagerHarness sm_,
        IPoolManager manager_,
        PoolSwapTest router_,
        MockERC20 usdc_,
        MockPriceOracle oracle_,
        address vault_,
        int24 lower_,
        int24 upper_
    ) {
        sm = sm_;
        manager = manager_;
        router = router_;
        usdc = usdc_;
        oracle = oracle_;
        vault = vault_;
        lower = lower_;
        upper = upper_;
        _key = sm_.poolKey();
        usdc.approve(address(router), type(uint256).max);
    }

    /// @notice E2 wiring (called once by the test after the role grant; later calls are no-ops).
    function wireRecentre(MockSwapAdapter adapter_, address keeper_) external {
        if (address(adapter) != address(0)) return; // one-shot: the fuzzer may call it too
        adapter = adapter_;
        keeper = keeper_;
    }

    receive() external payable {}

    function add(uint128 liquidity) external {
        liquidity = uint128(bound(liquidity, 1, 1e15));
        Position memory p = sm.activePosition();
        (int24 l, int24 u) = p.liquidity == 0 ? (lower, upper) : (p.tickLower, p.tickUpper);
        sm.exposed_addLiquidity(l, u, liquidity);
    }

    function remove(uint128 liquidity) external {
        uint128 active = sm.activePosition().liquidity;
        if (active == 0) return;
        sm.exposed_removeLiquidity(uint128(bound(liquidity, 1, active)));
    }

    function deposit(uint256 assets) external {
        assets = bound(assets, 1, 1_000_000e6);
        usdc.mint(address(sm), assets);
        vm.prank(vault);
        sm.onDeposit(assets);
    }

    function fundEth(uint256 amount) external {
        amount = bound(amount, 1, 10 ether);
        vm.deal(address(this), address(this).balance + amount);
        sm.exposed_fundEth{value: amount}();
    }

    function withdraw(uint256 assets) external {
        uint256 idle = sm.idleUsdc();
        if (idle == 0) return;
        vm.prank(vault);
        sm.payWithdrawal(address(0xBEEF), bound(assets, 1, idle));
    }

    function swap(bool zeroForOne, uint256 amount) external {
        amount = zeroForOne ? bound(amount, 1e9, 0.02 ether) : bound(amount, 1, 50e6);
        if (zeroForOne) vm.deal(address(this), address(this).balance + amount);
        else usdc.mint(address(this), amount);
        router.swap{value: zeroForOne ? amount : 0}(
            _key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: zeroForOne
                    ? 4_295_128_740
                    : 1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_341
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    /// @notice Oracle re-anchored on the pool price with a small offset (keeps adds mostly inside the guard).
    function moveOracle(int256 offsetBps) external {
        offsetBps = bound(offsetBps, -150, 150);
        (uint160 sp,,,) = manager.getSlot0(PoolId.wrap(PoolId.unwrap(sm.poolId())));
        uint256 p = uint256(sp) * sp / (1 << 96) * 1e30 / (1 << 96);
        p = p * uint256(10_000 + offsetBps) / 10_000;
        oracle.setPrice(p, block.timestamp);
        oracle.setSqrtPrice(_sqrtFromPrice(p));
    }

    /// @notice E2: the oracle jumps by up to ±30 % (often out of band), the venue quotes the oracle price, the keeper
    ///         re-centres after a random wait.
    function recentre(int256 moveBps, uint256 waitSecs) external {
        moveBps = bound(moveBps, -3000, 3000);
        vm.warp(vm.getBlockTimestamp() + bound(waitSecs, 0, 2 hours));
        (uint160 sp,,,) = manager.getSlot0(PoolId.wrap(PoolId.unwrap(sm.poolId())));
        uint256 p = uint256(sp) * sp / (1 << 96) * 1e30 / (1 << 96);
        p = p * uint256(10_000 + moveBps) / 10_000;
        oracle.setPrice(p, vm.getBlockTimestamp());
        oracle.setSqrtPrice(_sqrtFromPrice(p));
        adapter.setRate(address(0), address(usdc), p / 1e12);
        adapter.setRate(address(usdc), address(0), 1e48 / p);
        vm.prank(keeper);
        try sm.recentre(RecentreParams({minAmountOut: 0, swapData: "", deadline: vm.getBlockTimestamp()})) {
            if (_lastRecentreAt != 0 && vm.getBlockTimestamp() - _lastRecentreAt < minGapSeen) {
                minGapSeen = vm.getBlockTimestamp() - _lastRecentreAt;
            }
            _lastRecentreAt = vm.getBlockTimestamp();
            ++recentres;
        } catch {}
    }

    function pokeEdge() external {
        try sm.pokeEdge() {} catch {}
    }

    /// @notice Tokens sent straight to the strategy are not idle capital (USDC; ETH can't be sent, see receive()).
    function donateUsdc(uint256 amount) external {
        amount = bound(amount, 1, 1_000e6);
        usdc.mint(address(sm), amount);
        donatedUsdc += amount;
    }

    function _sqrtFromPrice(uint256 p) internal pure returns (uint256) {
        // sqrt(p / 1e30) · 2^96
        uint256 x = p * (1 << 96) / 1e30 * (1 << 96);
        uint256 r = x;
        uint256 y = (x + 1) / 2;
        while (y < r) {
            r = y;
            y = (x / y + y) / 2;
        }
        return r;
    }
}

/// @notice E1 + E2 invariants (state accumulates in idle balances and the position):
///         1. Token balances == idle accounting (+ USDC donations, which are never counted).
///         2. The pool's record of the strategy position == `activePosition()`; an empty position has no range.
///         3. The RiskEngine mirror == the strategy's position and idle ETH after every change.
contract StrategyManagerInvariantTest is StrategyManagerFixtures {
    using StateLibrary for IPoolManager;

    StrategyManagerHandler internal handler;

    function setUp() public {
        deployAll();
        handler = new StrategyManagerHandler(sm, manager, swapRouter, usdc, oracle, smVault, RANGE_LOWER, RANGE_UPPER);
        fundIdle(FUND_ETH, FUND_USDC);
        adapter = new MockSwapAdapter();
        vm.deal(address(adapter), 1_000_000 ether);
        usdc.mint(address(adapter), 10_000_000_000e6);
        sm.setSwapAdapter(ISwapAdapter(address(adapter)));
        sm.grantRole(Roles.KEEPER_ROLE, keeper);
        handler.wireRecentre(adapter, keeper);
        targetContract(address(handler));
    }

    MockSwapAdapter internal adapter;

    /// @notice E2: the USDC approval to the venue is always reset to 0 after a swap.
    function invariant_noStandingApproval() public view {
        assertEq(usdc.allowance(address(sm), address(adapter)), 0);
    }

    /// @notice E2: two successful re-centres are never closer than the minimum interval (5 min default).
    function invariant_recentresRespectMinInterval() public view {
        uint256 gap = handler.minGapSeen();
        if (gap != type(uint256).max) assertGe(gap, sm.minRecentreInterval());
    }

    /// @notice E2: after a re-centre the active range is tick-spacing aligned (the harness range is too).
    function invariant_activeRangeAligned() public view {
        Position memory p = sm.activePosition();
        assertEq(p.tickLower % 60, 0);
        assertEq(p.tickUpper % 60, 0);
    }

    function invariant_balancesMatchIdle() public view {
        assertEq(address(sm).balance, sm.idleEth(), "ETH");
        assertEq(usdc.balanceOf(address(sm)), sm.idleUsdc() + handler.donatedUsdc(), "USDC");
    }

    function invariant_poolPositionMatchesActive() public view {
        Position memory p = sm.activePosition();
        if (p.liquidity == 0) {
            assertEq(p.tickLower, 0);
            assertEq(p.tickUpper, 0);
            return;
        }
        (uint128 liq,,) = manager.getPositionInfo(poolId, address(sm), p.tickLower, p.tickUpper, sm.POSITION_SALT());
        assertEq(liq, p.liquidity);
    }

    function invariant_riskEngineMirrorsPosition() public view {
        Position memory p = sm.activePosition();
        Position memory r = mockRisk.position();
        if (r.liquidity == 0 && p.liquidity == 0) return;
        assertEq(r.liquidity, p.liquidity);
        assertEq(r.tickLower, p.tickLower);
        assertEq(r.tickUpper, p.tickUpper);
    }
}
