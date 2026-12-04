// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {StrategyManager} from "../../src/StrategyManager.sol";
import {Position, RecentreParams} from "../../src/interfaces/CuratedTypes.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockSwapAdapter} from "../mocks/MockSwapAdapter.sol";
import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";

/// @notice Swaps at a settable rate and does NOT enforce min out, so the strategy's own check is what reverts.
contract LaxSwapAdapter {
    mapping(address => mapping(address => uint256)) public rateWad;

    function setRate(address tokenIn, address tokenOut, uint256 r) external {
        rateWad[tokenIn][tokenOut] = r;
    }

    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256, bytes calldata)
        external
        payable
        returns (uint256 amountOut)
    {
        if (tokenIn != address(0)) IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn);
        amountOut = amountIn * rateWad[tokenIn][tokenOut] / 1e18;
        if (tokenOut == address(0)) {
            (bool ok,) = msg.sender.call{value: amountOut}("");
            require(ok, "eth");
        } else {
            IERC20(tokenOut).transfer(msg.sender, amountOut);
        }
    }

    receive() external payable {}
}

/// @notice DEMO (E2-lite): deployIdle keeps the buffer target, recentre from an out-of-range band, slippage bounds.
abstract contract RecentreBase is StrategyManagerFixtures {
    MockSwapAdapter internal adapter;

    function _wire() internal {
        _wireAdapter(address(new MockSwapAdapter()));
    }

    function _wireAdapter(address a) internal {
        adapter = MockSwapAdapter(payable(a));
        vm.deal(address(adapter), 100_000 ether);
        usdc.mint(address(adapter), 1_000_000_000e6);
        sm.setSwapAdapter(ISwapAdapter(address(adapter)));
        if (!sm.hasRole(Roles.KEEPER_ROLE, keeper)) sm.grantRole(Roles.KEEPER_ROLE, keeper);
    }

    /// @notice Adapter prices both directions at `priceWad` less `costBps`.
    function _setAdapterPrice(uint256 priceWad, uint256 costBps) internal {
        adapter.setRate(address(0), address(usdc), priceWad * (10_000 - costBps) / 10_000 / 1e12);
        adapter.setRate(address(usdc), address(0), Math.mulDiv(1e48, 10_000 - costBps, priceWad * 10_000));
    }

    function _params() internal view returns (RecentreParams memory) {
        return RecentreParams({minAmountOut: 0, swapData: "", deadline: block.timestamp});
    }
}

contract StrategyManagerDeployIdleTest is RecentreBase {
    function setUp() public {
        deployAll();
        _wire();
        _setAdapterPrice(oraclePrice(), 0);
        fundIdle(0, 1_000_000e6);
    }

    function test_deployIdle_keepsBufferTarget() public {
        uint256 nav0 = sm.totalNav();
        vm.prank(keeper);
        sm.deployIdle(_params());
        Position memory p = sm.activePosition();
        (int24 tl, int24 tu) = sm.targetRange();
        assertEq(p.tickLower, tl);
        assertEq(p.tickUpper, tu);
        assertGt(p.liquidity, 0);
        uint256 nav1 = sm.totalNav();
        assertApproxEqAbs(nav1, nav0, 10, "NAV conserved (adapter at the oracle price)");
        // 15 % of NAV stays idle in USDC (plus sizing dust of a few units).
        assertApproxEqRel(sm.idleUsdc(), nav1 * 1500 / 10_000, 1e14);
        assertGe(sm.idleUsdc(), nav1 * 1500 / 10_000 - 1);
    }

    function test_deployIdle_revertsWhenNothingAboveTarget() public {
        vm.prank(keeper);
        sm.deployIdle(_params());
        vm.expectPartialRevert(StrategyManager.StrategyManager__NothingToDeploy.selector);
        vm.prank(keeper);
        sm.deployIdle(_params());
    }

    /// @notice T5: an adapter 1 % worse than the oracle fails the 50 bps oracle floor; a params floor above the
    ///         output also reverts.
    function test_deployIdle_revertsOnSlippage() public {
        _wireAdapter(address(new LaxSwapAdapter()));
        _setAdapterPrice(oraclePrice(), 100);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        vm.prank(keeper);
        sm.deployIdle(_params());

        _setAdapterPrice(oraclePrice(), 0);
        RecentreParams memory rp = _params();
        rp.minAmountOut = type(uint128).max;
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        vm.prank(keeper);
        sm.deployIdle(rp);
    }

    function test_deployIdle_onlyKeeperAndDeadline() public {
        vm.expectRevert();
        vm.prank(alice);
        sm.deployIdle(_params());

        RecentreParams memory rp = _params();
        rp.deadline = block.timestamp - 1;
        vm.expectRevert(IStrategyManager.StrategyManager__DeadlineExpired.selector);
        vm.prank(keeper);
        sm.deployIdle(rp);
    }
}

contract StrategyManagerRecentreTest is RecentreBase {
    int24 internal bandLower;
    int24 internal bandUpper;

    /// @dev Pool and oracle at 3,750; position on a 3,500–4,000 band; then the price crashes to 1,670: the pool is
    ///      pushed below the band (to 3,400, where it has no liquidity), the oracle reads 1,670.
    function setUp() public {
        deployAtPrice(3750e18);
        _wire();
        fundIdle(100 ether, 1_000_000e6);
        bandLower = _floor(TickMath.getTickAtSqrtPrice(priceToSqrtPriceX96(3500e18)));
        bandUpper = _floor(TickMath.getTickAtSqrtPrice(priceToSqrtPriceX96(4000e18))) + 60;
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            poolSqrtPrice(),
            TickMath.getSqrtPriceAtTick(bandLower),
            TickMath.getSqrtPriceAtTick(bandUpper),
            10 ether,
            37_500e6
        );
        sm.exposed_addLiquidity(bandLower, bandUpper, l);
    }

    function _crashTo1670() internal {
        swap(alice, true, -1000 ether, priceToSqrtPriceX96(3400e18), "");
        setOraclePrice(1670e18);
        _setAdapterPrice(1670e18, 6); // ≈ 6.25 bps external swap cost (backtest)
    }

    function test_recentre_fromOutOfRange_3500to4000_at1670() public {
        _crashTo1670();
        (bool needed, uint8 reason) = sm.shouldRecentre();
        assertTrue(needed);
        assertEq(reason, 1);
        uint256 navBefore = sm.exposed_navAt(oraclePrice(), oracleSqrtPrice()).total; // pool is off: bypass guard
        uint256 idleUsdcBefore = sm.idleUsdc();

        vm.prank(keeper);
        sm.recentre(_params());

        Position memory p = sm.activePosition();
        (int24 tl, int24 tu) = sm.targetRange();
        assertEq(p.tickLower, tl);
        assertEq(p.tickUpper, tu);
        assertLt(TickMath.getSqrtPriceAtTick(tl), oracleSqrtPrice());
        assertGt(TickMath.getSqrtPriceAtTick(tu), oracleSqrtPrice());
        assertEq(poolSqrtPrice(), oracleSqrtPrice(), "empty pool repriced to the oracle");
        (needed,) = sm.shouldRecentre();
        assertFalse(needed);

        uint256 navAfter = sm.totalNav(); // guard passes now
        assertLe(navAfter, navBefore, "never creates value");
        assertGe(navAfter, navBefore - navBefore * 7 / 10_000, "lost at most the swap cost");
        assertGe(sm.idleUsdc(), idleUsdcBefore, "buffer untouched");
    }

    function test_recentre_revertsWhenInRange() public {
        vm.expectRevert(IStrategyManager.StrategyManager__RecentreNotNeeded.selector);
        vm.prank(keeper);
        sm.recentre(_params());
    }

    function test_recentre_revertsOnSlippage() public {
        _crashTo1670();
        _wireAdapter(address(new LaxSwapAdapter()));
        _setAdapterPrice(1670e18, 100);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        vm.prank(keeper);
        sm.recentre(_params());
    }

    function test_recentre_revertsAfterDeadline() public {
        _crashTo1670();
        RecentreParams memory rp = _params();
        rp.deadline = block.timestamp - 1;
        vm.expectRevert(IStrategyManager.StrategyManager__DeadlineExpired.selector);
        vm.prank(keeper);
        sm.recentre(rp);
    }

    function test_recentre_onlyKeeper() public {
        _crashTo1670();
        vm.expectRevert();
        vm.prank(alice);
        sm.recentre(_params());
    }

    function _floor(int24 t) internal pure returns (int24) {
        int24 r = t % 60;
        return r < 0 ? t - r - 60 : t - r;
    }
}
