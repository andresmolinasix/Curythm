// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {Position} from "../../src/interfaces/CuratedTypes.sol";

import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";
import {StrategyManagerHarness} from "../utils/StrategyManagerHarness.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @dev Drives the strategy through adds, removes, vault deposits/withdrawals, third-party swaps, oracle moves and
///      direct token donations. Reverting actions (guard, bounds) are allowed (fail_on_revert = false).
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

/// @notice E1 invariants (state accumulates in idle balances and the position):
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
        targetContract(address(handler));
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
