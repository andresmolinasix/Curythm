#!/usr/bin/env bash
# DEMO ONLY — one-command clean start for the pitch (Windows, Git Bash), from the demo repo root:
#   bash script/demo/pitch_reset.sh [path/to/frontend]        (default ../UHI-11-fe/frontend)
# 1. stops whatever listens on 8545 (Anvil) and 3000 (the frontend dev server);
# 2. starts a fresh Anvil fork of Unichain Sepolia (chain id 31337) in its own minimised window;
# 3. deploys the stack and seeds it (anvil_lifecycle.sh: signed price, 1,000 USDC deposit, deployIdle, 10% redeem,
#    local test wallet with 100 ETH and 10,000 test USDC), and rewrites the frontend's .env.local;
# 4. starts `npm run dev` in its own minimised window and pre-compiles the demo pages;
# 5. turns on the price keep-alive (Scenario panel on /strategy).
# Close the two minimised windows to stop everything.
set -uo pipefail
FE="${1:-../UHI-11-fe/frontend}"
[ -f "$FE/package.json" ] || { echo "frontend not found: $FE"; exit 1; }
FEW=$(cd "$FE" && pwd -W)
R=http://127.0.0.1:8545
ps() { powershell.exe -NoProfile -Command "$1"; }

echo "1/5 stopping Anvil (8545) and the dev server (3000)"
ps "Get-NetTCPConnection -LocalPort 8545,3000 -State Listen -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id \$_.OwningProcess -Force -ErrorAction SilentlyContinue }"
sleep 2

echo "2/5 starting a fresh Anvil fork"
ANVIL=$(cygpath -w "$(command -v anvil)")
ps "Start-Process -WindowStyle Minimized -FilePath '$ANVIL' -ArgumentList '--fork-url','https://sepolia.unichain.org','--chain-id','31337'"
for i in $(seq 1 60); do cast chain-id --rpc-url $R >/dev/null 2>&1 && break; sleep 1; done
[ "$(cast chain-id --rpc-url $R 2>/dev/null)" = "31337" ] || { echo "Anvil did not start"; exit 1; }

echo "3/5 deploying and seeding the stack"
bash script/demo/anvil_lifecycle.sh "$FE" "$R" || exit 1

echo "4/5 starting the frontend"
ps "Start-Process -WindowStyle Minimized -WorkingDirectory '$FEW' -FilePath 'cmd.exe' -ArgumentList '/k','npm run dev'"
for i in $(seq 1 90); do curl -s -o /dev/null -m 5 http://localhost:3000/ && break; sleep 2; done
for p in / /vault /strategy /swap; do curl -s -o /dev/null -m 180 "http://localhost:3000$p"; done

echo "5/5 price keep-alive on"
curl -s -m 90 -X POST http://localhost:3000/api/scenario -H "content-type: application/json" -d '{"action":"keep-alive","on":true}' \
  | python -c "import json,sys; d=json.load(sys.stdin); print('  keep-alive', 'on' if d.get('keepAlive') else 'FAILED: '+str(d.get('error')))"

echo
echo "Ready: open http://localhost:3000 (reload any open tab), click \"Use local test wallet\"."
