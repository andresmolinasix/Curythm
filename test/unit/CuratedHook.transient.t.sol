// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm} from "forge-std/Vm.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {FEE_REASON_ORACLE_FAILED, FEE_REASON_SURCHARGED, HookConfig, WAD} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {CuratedHookHarness} from "../utils/CuratedHookHarness.sol";
import {BeforeSwapTestBase} from "./CuratedHook.beforeSwap.t.sol";

/// @dev Runs several swaps inside ONE unlock (one transaction) and records the hook's transient pricing right after
///      each swap returns, i.e. exactly what that swap's afterSwap saw (nothing writes it between afterSwap and the
///      return). Before each swap it sets the mock oracle's failure mode. Settles the net deltas at the end.
contract MultiSwapper is IUnlockCallback {
    using TransientStateLibrary for IPoolManager;

    struct Step {
        bool zeroForOne;
        int256 amountSpecified;
        FailureModes.Mode oracleMode;
    }

    IPoolManager internal immutable manager;
    CuratedHookHarness internal immutable hook;
    MockPriceOracle internal immutable oracle;

    constructor(IPoolManager manager_, CuratedHookHarness hook_, MockPriceOracle oracle_) {
        manager = manager_;
        hook = hook_;
        oracle = oracle_;
    }

    receive() external payable {}

    function run(PoolKey calldata key, Step[] calldata steps) external returns (CuratedHook.Pricing[] memory seen) {
        seen = abi.decode(manager.unlock(abi.encode(key, steps)), (CuratedHook.Pricing[]));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager), "only PM");
        (PoolKey memory key, Step[] memory steps) = abi.decode(data, (PoolKey, Step[]));
        CuratedHook.Pricing[] memory seen = new CuratedHook.Pricing[](steps.length);
        for (uint256 i; i < steps.length; ++i) {
            oracle.setMode(steps[i].oracleMode);
            manager.swap(
                key,
                SwapParams({
                    zeroForOne: steps[i].zeroForOne,
                    amountSpecified: steps[i].amountSpecified,
                    sqrtPriceLimitX96: steps[i].zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
                }),
                ""
            );
            seen[i] = hook.swapPricing();
        }
        _resolve(key.currency0);
        _resolve(key.currency1);
        return abi.encode(seen);
    }

    function _resolve(Currency c) internal {
        int256 d = manager.currencyDelta(address(this), c);
        if (d < 0) {
            uint256 owed = uint256(-d);
            if (c.isAddressZero()) {
                manager.settle{value: owed}();
            } else {
                manager.sync(c);
                require(IERC20(Currency.unwrap(c)).transfer(address(manager), owed), "transfer");
                manager.settle();
            }
        } else if (d > 0) {
            manager.take(c, address(this), uint256(d));
        }
    }
}

/// @notice D3 owner requirements on the transient handoff and future timestamps, observed inside one transaction.
contract CuratedHookTransientTest is BeforeSwapTestBase {
    CuratedHookHarness internal harness;
    MultiSwapper internal swapper;
    uint256 internal startPrice;

    function setUp() public {
        _setUpPool();
        harness = CuratedHookHarness(address(curatedHook));
        swapper = new MultiSwapper(manager, harness, oracle);
        vm.deal(address(swapper), 100 ether);
        usdc.mint(address(swapper), 1_000_000e6);
        startPrice = sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK));
        mockTrigger.setMultiplier(2e18);
        mockTrigger.setDirectionFilter(1); // surcharge ETH sells only
        _coverageRiskHeadroom();
    }

    /// @dev Deploys the harness instead of the plain hook (same constructor, same flags).
    function _hookInitCode() internal view override returns (bytes memory) {
        return abi.encodePacked(
            type(CuratedHookHarness).creationCode,
            abi.encode(
                manager,
                address(this),
                Currency.wrap(address(usdc)),
                IPriceOracle(address(oracle)),
                IToxicityTrigger(address(mockTrigger)),
                IRiskEngine(address(mockRisk)),
                defaultHookConfig()
            )
        );
    }

    /// @notice Owner (b): first swap surcharged, second (opposite direction) with a failed oracle read, in one
    ///         transaction. The second swap's afterSwap sees the base-fee fallback values, not the first swap's.
    function test_transient_twoSwapsOneTx_surchargedThenOracleFailed() public {
        MultiSwapper.Step[] memory steps = new MultiSwapper.Step[](2);
        steps[0] = MultiSwapper.Step(true, -0.5 ether, FailureModes.Mode.Normal);
        steps[1] = MultiSwapper.Step(false, -1500e6, FailureModes.Mode.Revert);
        CuratedHook.Pricing[] memory seen = swapper.run(key, steps);

        assertEq(seen[0].fee, 6000);
        assertEq(seen[0].multiplierWad, 2e18);
        assertEq(seen[0].reason, FEE_REASON_SURCHARGED);
        assertTrue(seen[0].oracleOk);
        assertEq(seen[0].oraclePrice, startPrice);

        assertEq(seen[1].fee, 3000, "base fee, not the first swap's 6000");
        assertEq(seen[1].multiplierWad, WAD);
        assertEq(seen[1].reason, FEE_REASON_ORACLE_FAILED);
        assertFalse(seen[1].oracleOk, "oracle flag reset");
        assertEq(seen[1].oracleAge, 0);
        assertEq(seen[1].oraclePrice, 0, "price reset");
    }

    /// @notice The reverse order: a failed read first, then a surcharged swap, each sees its own values.
    function test_transient_twoSwapsOneTx_oracleFailedThenSurcharged() public {
        warpBy(7);
        MultiSwapper.Step[] memory steps = new MultiSwapper.Step[](2);
        steps[0] = MultiSwapper.Step(false, -1500e6, FailureModes.Mode.ShortReturn);
        steps[1] = MultiSwapper.Step(true, -0.5 ether, FailureModes.Mode.Normal);
        CuratedHook.Pricing[] memory seen = swapper.run(key, steps);

        assertEq(seen[0].fee, 3000);
        assertEq(seen[0].reason, FEE_REASON_ORACLE_FAILED);
        assertFalse(seen[0].oracleOk);
        assertEq(seen[1].fee, 6000);
        assertEq(seen[1].reason, FEE_REASON_SURCHARGED);
        assertTrue(seen[1].oracleOk);
        assertEq(seen[1].oracleAge, 7, "age = now - ts");
    }

    /// @notice Owner (a): ts = now+1 … now+5 → valid, age 0; now+6 → ORACLE_FAILED, base fee, the swap succeeds.
    function test_futureTimestamp_agesZeroUpToFive_failedAtSix() public {
        for (uint256 d = 1; d <= 6; ++d) {
            setOraclePriceAt(startPrice, NOW + d);
            MultiSwapper.Step[] memory steps = new MultiSwapper.Step[](1);
            steps[0] = MultiSwapper.Step(true, -0.1 ether, FailureModes.Mode.Normal);
            CuratedHook.Pricing memory p = swapper.run(key, steps)[0];
            if (d <= 5) {
                assertTrue(p.oracleOk, "valid");
                assertEq(p.oracleAge, 0, "future ts counts as age 0");
                assertEq(p.reason, FEE_REASON_SURCHARGED);
                assertEq(p.fee, 6000);
            } else {
                assertFalse(p.oracleOk, "now + 6 is invalid");
                assertEq(p.reason, FEE_REASON_ORACLE_FAILED);
                assertEq(p.fee, 3000);
            }
        }
    }

    /// @notice D4: in one transaction, a surcharged swap then an opposite swap with a failed oracle read. Each swap's
    ///         SwapClassified (and its RiskEngine record) carries its own pricing; the second shows the fallback
    ///         values (base fee, 1x, not flagged, oracleAge type(uint256).max), never the first swap's.
    function test_afterSwap_twoSwapsOneTx_eachClassifiedWithItsOwnPricing() public {
        MultiSwapper.Step[] memory steps = new MultiSwapper.Step[](2);
        steps[0] = MultiSwapper.Step(true, -0.5 ether, FailureModes.Mode.Normal);
        steps[1] = MultiSwapper.Step(false, -1500e6, FailureModes.Mode.Revert);
        vm.recordLogs();
        swapper.run(key, steps);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 n;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(curatedHook) || logs[i].topics[0] != ICuratedHook.SwapClassified.selector) {
                continue;
            }
            (bool zeroForOne,,, uint24 fee, uint256 m, bool flagged, uint256 age, uint8 reason) =
                abi.decode(logs[i].data, (bool, int128, int128, uint24, uint256, bool, uint256, uint8));
            if (n == 0) {
                assertTrue(zeroForOne);
                assertEq(fee, 6000);
                assertEq(m, 2e18);
                assertTrue(flagged);
                assertEq(age, 0);
                assertEq(reason, FEE_REASON_SURCHARGED);
            } else {
                assertFalse(zeroForOne);
                assertEq(fee, 3000, "not the first swap's fee");
                assertEq(m, WAD);
                assertFalse(flagged, "not the first swap's flag");
                assertEq(age, type(uint256).max, "failed read");
                assertEq(reason, FEE_REASON_ORACLE_FAILED);
            }
            ++n;
        }
        assertEq(n, 2, "one SwapClassified per swap");
        assertEq(mockRisk.lastRecord().oraclePrice, 0, "second record: no oracle price");
        assertFalse(mockRisk.lastRecord().flagged);
    }
}
