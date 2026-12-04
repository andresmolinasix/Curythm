#!/usr/bin/env bash
# DEMO ONLY — local Anvil lifecycle: fresh throwaway keys (they exist only on this fork), deploy the full stack,
# first signed price, deposit 1,000 USDC, deployIdle, NAV, redeem 10%. Writes script/demo/.out/env.sh (for
# scenario.py) and, if given, the frontend's .env.local.
# Usage (repo root, Git Bash):
#   anvil --fork-url https://sepolia.unichain.org --chain-id 31337       # terminal 1 (own id: MetaMask keeps it
#                                                                          apart from the real Unichain Sepolia)
#   bash script/demo/anvil_lifecycle.sh [path/to/frontend] [rpc]          # terminal 2
set -uo pipefail
FE="${1:-}"; R="${2:-http://127.0.0.1:8545}"
OUT="script/demo/.out"; mkdir -p "$OUT"
# nk VAR_ADDR VAR_KEY: a fresh random key pair (fork only).
nk() {
  local j a k
  j=$(cast wallet new --json)
  a=$(echo "$j" | python -c "import json,sys;print(json.load(sys.stdin)['data'][0]['address'])")
  k=$(echo "$j" | python -c "import json,sys;print(json.load(sys.stdin)['data'][0]['private_key'])")
  printf -v "$1" '%s' "${a//$'\r'/}"; printf -v "$2" '%s' "${k//$'\r'/}"
}
nk AA AK; nk KA KK; nk _x SKA; nk _x SKB; nk _x SKC
for a in $AA $KA; do cast rpc anvil_setBalance $a 0x56BC75E2D63100000 --rpc-url $R >/dev/null; done
export DEMO_ADMIN=$AA DEMO_KEEPER=$KA ORACLE_SIGNER_KEY_A=$SKA ORACLE_SIGNER_KEY_B=$SKB ORACLE_SIGNER_KEY_C=$SKC
cast rpc evm_mine --rpc-url $R >/dev/null
forge script script/demo/DeployDemo.s.sol --rpc-url $R --broadcast --private-key $AK >"$OUT/deploy.log" 2>&1
grep -qE "SUCCESSFUL" "$OUT/deploy.log" || { echo "deploy failed"; tail -20 "$OUT/deploy.log"; exit 1; }
g() { sed -n "s/.*$1=\(0x[0-9a-fA-F]*\).*/\1/p" "$OUT/deploy.log" | head -1; }
V=$(g VAULT); S=$(g STRATEGY); O=$(g ORACLE); U=$(g USDC); H=$(g HOOK); RT=$(g SWAP_ROUTER)
cat >"$OUT/env.sh" <<EOF
R=$R; V=$V; S=$S; O=$O; U=$U; H=$H; RT=$RT
AA=$AA; AK=$AK; KA=$KA; KK=$KK
export ORACLE_SIGNER_KEY_A=$SKA ORACLE_SIGNER_KEY_B=$SKB ORACLE_SIGNER_KEY_C=$SKC
EOF
grep "NEXT_PUBLIC" "$OUT/deploy.log" | sed 's/^ *//' >"$OUT/frontend.env"
echo "deployed: vault $V strategy $S oracle $O"

cast rpc evm_mine --rpc-url $R >/dev/null
ORACLE=$O PRICE_TICK=-195600 forge script script/demo/PushPrice.s.sol --rpc-url $R --broadcast --start-fresh \
  --private-key $KK 2>&1 | grep -E "pushed|Error"

tx() { cast send "$@" --private-key $KK --rpc-url $R 2>&1 | grep -E "^status|Error|revert" | head -3; }
nav() { echo "  nav $(cast call $S 'totalNav()(uint256)' --rpc-url $R 2>&1 | head -1)"; }
echo "deposit 1,000 USDC"; tx $U "approve(address,uint256)" $V 1000000000000; tx $V "deposit(uint256,address)" 1000000000 $KA
echo "  shares $(cast call $V 'balanceOf(address)(uint256)' $KA --rpc-url $R)"; nav
echo "deployIdle"; tx $S "deployIdle((uint256,bytes,uint256))" "(0,0x,9999999999)"; nav
echo "  range $(cast call $S 'targetRange()(int24,int24)' --rpc-url $R | tr '\n' ' ')"
SH=$(cast call $V 'balanceOf(address)(uint256)' $KA --rpc-url $R | cut -d' ' -f1)
HALF=$(python -c "print($SH//10)")
echo "redeem 10% of the shares"; B0=$(cast call $U 'balanceOf(address)(uint256)' $KA --rpc-url $R | cut -d' ' -f1)
tx $V "redeem(uint256,address,address)" $HALF $KA $KA
B1=$(cast call $U 'balanceOf(address)(uint256)' $KA --rpc-url $R | cut -d' ' -f1)
echo "  received $(python -c "print(($B1-$B0)/1e6)") USDC"; nav

E=$(g RISK_ENGINE); RP=$(g HEDGE_REPORTER)
echo "ENGINE=$E; REPORTER=$RP" >>"$OUT/env.sh"
# The frontend's built-in local test wallet: a fresh address Anvil impersonates (sends its transactions without a
# key or MetaMask), with test ETH and 10,000 test USDC (more from the vault page's faucet button).
nk LW _lwk
cast rpc anvil_impersonateAccount $LW --rpc-url $R >/dev/null
cast rpc anvil_setBalance $LW 0x56BC75E2D63100000 --rpc-url $R >/dev/null
cast send $U "mint(address,uint256)" $LW 10000000000 --private-key $KK --rpc-url $R >/dev/null
echo "LW=$LW" >>"$OUT/env.sh"
if [ -n "$FE" ]; then
  {
    echo "# Anvil fork of Unichain Sepolia (own chain id): throwaway fork-only keys"
    cat "$OUT/frontend.env"
    echo "NEXT_PUBLIC_CURATED_STATE_VIEW=0xc199F1072a74D4e905ABa1A84d9a45E2546B6222"
    # "localhost" rather than 127.0.0.1: MetaMask refuses a new network whose RPC URL another network already uses.
    echo "NEXT_PUBLIC_UNICHAIN_SEPOLIA_RPC_URL=${R/127.0.0.1/localhost}"
    echo "NEXT_PUBLIC_CHAIN_ID=$(cast chain-id --rpc-url $R)"
    echo "NEXT_PUBLIC_LOCAL_WALLET=$LW"
    echo "OPERATOR_ENABLED=1"
    echo "OPERATOR_RPC_URL=$R"
    echo "OPERATOR_KEEPER_KEY=$KK"
    echo "ORACLE_SIGNER_KEY_A=$SKA"
    echo "ORACLE_SIGNER_KEY_B=$SKB"
    echo "ORACLE_SIGNER_KEY_C=$SKC"
    echo "# Volatility scenario panel on /strategy (demo only)"
    echo "SCENARIO_DEMO_DIR=$(pwd -W 2>/dev/null || pwd)"
    echo "SCENARIO_PYTHON=python"
  } >"$FE/.env.local"
  echo "frontend env written: $FE/.env.local (restart npm run dev)"
fi
echo "next: python script/demo/scenario.py --env $OUT/env.sh --phases calm,shock,trend,stall,recovery"
