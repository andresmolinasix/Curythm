// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console} from "forge-std/Script.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {CuratedVault} from "../../src/CuratedVault.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {RiskEngine} from "../../src/RiskEngine.sol";
import {StrategyManager} from "../../src/StrategyManager.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {HookConfig, LastMove, PriceUpdate, RECENTRE_METHOD_A, RangeConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {MockHedgeReporter} from "../../test/mocks/MockHedgeReporter.sol";
import {V1_FLAGS} from "../../test/mocks/NoOpV1Hook.sol";
import {GasBudget} from "../../test/utils/GasBudget.sol";
import {HookMiner} from "../../test/utils/HookMiner.sol";
import {DemoSwapAdapter} from "./DemoSwapAdapter.sol";

/// @title DeployDemo — DEMO ONLY: deploys the full Curated Liquidity stack on the official v4 PoolManager
/// @notice Same wiring as test/e2e/Lifecycle.t.sol, on a live network (Unichain Sepolia) or a fork of it:
///         test USDC, PriceOracle (2 of 3 signers), TimeWindowTrigger (W 12 s, > 5 bps, k 2.0), RiskEngine, the
///         CuratedHook at a mined CREATE2 address, StrategyManager, CuratedVault, the simulated swap venue
///         (DemoSwapAdapter, oracle price − 5 bps), MockHedgeReporter and a PoolSwapTest router. Initializes the
///         pool and pushes the first signed price. Prints the frontend env lines.
///
///         Env: DEMO_ADMIN (broadcaster and admin of every contract), DEMO_KEEPER (keeper + demo trader),
///         ORACLE_SIGNER_KEY_A/B/C (throwaway signer keys: their addresses are registered, two of them sign the first
///         price). Optional: POOL_MANAGER (default: Unichain Sepolia), START_TICK (default −195,600 ≈ 3,203.50
///         USDC/ETH), ADAPTER_ETH (default 0.3 ether), KEEPER_ETH (default 0.1 ether).
///
///         Rehearse:  anvil --fork-url https://sepolia.unichain.org --chain-id 1301, then
///                    forge script script/demo/DeployDemo.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --unlocked
///                    --sender $DEMO_ADMIN   (after anvil_impersonateAccount + anvil_setBalance)
///         Real:      forge script script/demo/DeployDemo.s.sol --rpc-url https://sepolia.unichain.org --broadcast
///                    --account curythm-demo --sender $DEMO_ADMIN
contract DeployDemo is Script {
    address internal constant UNICHAIN_SEPOLIA_POOL_MANAGER = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC;
    uint256 internal constant HOOK_MINER_MAX_LOOP = 200_000;
    int24 internal constant TICK_SPACING = 60;

    struct Deployed {
        MockERC20 usdc;
        PriceOracle oracle;
        TimeWindowTrigger trigger;
        RiskEngine engine;
        CuratedHook hook;
        StrategyManager sm;
        CuratedVault vault;
        MockHedgeReporter reporter;
        DemoSwapAdapter adapter;
        PoolSwapTest router;
    }

    function hookConfig() internal pure returns (HookConfig memory) {
        return HookConfig({
            baseFee: 3000,
            minFee: 2400,
            maxFee: 6000,
            maxMultiplierWad: 2e18,
            oracleAlertAge: 330,
            maxOracleAge: 360,
            oracleGas: GasBudget.ORACLE_CAP,
            triggerGas: GasBudget.TRIGGER_CAP,
            riskGas: GasBudget.RISK_CAP,
            maxPoolOracleDeviationBps: 10
        });
    }

    function rangeConfig() internal pure returns (RangeConfig memory) {
        return RangeConfig({
            widthBelowBps: 460,
            widthAboveBps: 430,
            edgeBufferBps: 50,
            edgeDwell: 300,
            method: RECENTRE_METHOD_A,
            maxSlippageBps: 50,
            maxPoolOracleDeviationBps: 100
        });
    }

    function run() external returns (Deployed memory d) {
        address admin = vm.envAddress("DEMO_ADMIN");
        address keeper = vm.envAddress("DEMO_KEEPER");
        uint256[3] memory keys =
            [vm.envUint("ORACLE_SIGNER_KEY_A"), vm.envUint("ORACLE_SIGNER_KEY_B"), vm.envUint("ORACLE_SIGNER_KEY_C")];
        IPoolManager manager = IPoolManager(vm.envOr("POOL_MANAGER", UNICHAIN_SEPOLIA_POOL_MANAGER));
        int24 startTick = int24(vm.envOr("START_TICK", int256(-195_600)));
        uint256 adapterEth = vm.envOr("ADAPTER_ETH", uint256(0.3 ether));
        uint256 keeperEth = vm.envOr("KEEPER_ETH", uint256(0.1 ether));
        require(address(manager).code.length != 0, "DeployDemo: no PoolManager at that address");

        address[] memory signers = new address[](3);
        for (uint256 i; i < 3; ++i) {
            signers[i] = vm.addr(keys[i]);
        }

        vm.startBroadcast(admin);

        d.usdc = new MockERC20("Demo USD Coin", "USDC", 6);
        d.oracle = new PriceOracle(admin, signers, 2);
        d.trigger = new TimeWindowTrigger(admin, 12, 5, 2e18);
        d.engine = new RiskEngine(admin, 0.5e18, hookConfig().oracleAlertAge);
        d.hook = _deployHook(manager, admin, d);
        d.sm =
            new StrategyManager(manager, ICuratedHook(address(d.hook)), IERC20(address(d.usdc)), admin, rangeConfig());
        d.vault = new CuratedVault(IERC20(address(d.usdc)), IStrategyManager(address(d.sm)), admin);
        d.reporter = new MockHedgeReporter();
        d.reporter.setRiskEngine(IRiskEngine(address(d.engine)));
        d.adapter = new DemoSwapAdapter(admin, IPriceOracle(address(d.oracle)), address(d.usdc), 5);
        d.router = new PoolSwapTest(manager);

        // Wiring (same order as the lifecycle test).
        d.engine.bind(address(d.hook), address(d.sm), address(d.reporter));
        d.hook.registerStrategyManager(address(d.sm));
        d.sm.bindVault(address(d.vault));
        d.sm.setSwapAdapter(ISwapAdapter(address(d.adapter)));
        d.sm.grantRole(Roles.KEEPER_ROLE, keeper);

        // Pool at the start price, and the first signed price at the same level.
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(startTick);
        manager.initialize(
            PoolKey({
                currency0: Currency.wrap(address(0)),
                currency1: Currency.wrap(address(d.usdc)),
                fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
                tickSpacing: TICK_SPACING,
                hooks: IHooks(address(d.hook))
            }),
            sqrtP
        );
        PriceUpdate memory u = PriceUpdate({
            price: LPMath.priceWadFromSqrtPriceX96(sqrtP),
            sqrtPriceX96: sqrtP,
            timestamp: block.timestamp,
            lastMove: LastMove(0, 0, 0)
        });
        d.oracle.update(u, _sign(d.oracle, u, keys));

        // Inventory: the venue holds ETH and USDC; the keeper (also the demo trader) gets gas ETH and test USDC.
        (bool ok,) = address(d.adapter).call{value: adapterEth}("");
        require(ok, "DeployDemo: fund adapter");
        d.usdc.mint(address(d.adapter), 10_000_000e6);
        (ok,) = keeper.call{value: keeperEth}("");
        require(ok, "DeployDemo: fund keeper");
        d.usdc.mint(keeper, 10_000_000e6);

        vm.stopBroadcast();

        _print(d, admin, keeper, signers);
    }

    /// @dev Mines a salt so the hook address carries exactly V1_FLAGS, then deploys through the CREATE2 factory.
    function _deployHook(IPoolManager manager, address admin, Deployed memory d) internal returns (CuratedHook) {
        bytes memory initCode = abi.encodePacked(
            type(CuratedHook).creationCode,
            abi.encode(
                manager,
                admin,
                Currency.wrap(address(d.usdc)),
                IPriceOracle(address(d.oracle)),
                IToxicityTrigger(address(d.trigger)),
                IRiskEngine(address(d.engine)),
                hookConfig()
            )
        );
        (address predicted, bytes32 salt) = HookMiner.find(CREATE2_FACTORY, V1_FLAGS, initCode, HOOK_MINER_MAX_LOOP);
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(salt, initCode));
        require(ok && predicted.code.length != 0, "DeployDemo: hook deployment failed");
        return CuratedHook(predicted);
    }

    /// @dev The two signers with the lowest addresses sign, sorted by address (PriceOracle quorum 2).
    function _sign(PriceOracle oracle, PriceUpdate memory u, uint256[3] memory keys)
        internal
        view
        returns (bytes[] memory sigs)
    {
        bytes32 digest = oracle.hashUpdate(u);
        for (uint256 i; i < 3; ++i) {
            for (uint256 j = i + 1; j < 3; ++j) {
                if (vm.addr(keys[j]) < vm.addr(keys[i])) (keys[i], keys[j]) = (keys[j], keys[i]);
            }
        }
        sigs = new bytes[](2);
        for (uint256 i; i < 2; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }
    }

    function _print(Deployed memory d, address admin, address keeper, address[] memory signers) internal pure {
        console.log("# --- frontend/.env.local (public part) ---");
        console.log("NEXT_PUBLIC_CURATED_SOURCE=chain");
        console.log(string.concat("NEXT_PUBLIC_CURATED_VAULT=", vm.toString(address(d.vault))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_STRATEGY=", vm.toString(address(d.sm))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_HOOK=", vm.toString(address(d.hook))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_ORACLE=", vm.toString(address(d.oracle))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_USDC=", vm.toString(address(d.usdc))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_SWAP_ROUTER=", vm.toString(address(d.router))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_RISK_ENGINE=", vm.toString(address(d.engine))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_HEDGE_REPORTER=", vm.toString(address(d.reporter))));
        console.log(string.concat("NEXT_PUBLIC_CURATED_TRIGGER=", vm.toString(address(d.trigger))));
        console.log("# --- other addresses ---");
        console.log(string.concat("# swap venue (DemoSwapAdapter): ", vm.toString(address(d.adapter))));
        console.log(string.concat("# admin: ", vm.toString(admin), "  keeper: ", vm.toString(keeper)));
        console.log(
            string.concat(
                "# signers: ", vm.toString(signers[0]), " ", vm.toString(signers[1]), " ", vm.toString(signers[2])
            )
        );
    }
}
