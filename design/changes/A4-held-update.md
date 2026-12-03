# A4: held oracle update (interface change request)

Status: **approved by the owner (2026-12-03).** The interface diff lands together with the implementation in the A4 PR (PriceOracle must implement the new return type in the same commit), followed by the `v1-frozen` re-tag. Implementation: a short lane A session (task A4), after approval.

## Problem (found while designing the crash-recovery screen)

A1 rejects an update whose move exceeds the time-scaled recovery bound (`PriceOracle__ChangeTooLarge`). While updates are being rejected, the stored price is still the old one: it can be wrong by more than the vault haircut (10 bps) yet under `maxOracleAge` (360 s) old, so the staleness guard does not trip. Deposits and withdrawals would run at a wrong NAV for up to the time the bound needs to catch up.

## Change

1. A bound-rejected update **does not revert**. `update()` returns `false`, stores a `heldSince` timestamp (the first rejection since the last accepted update; later rejections keep it) and emits `UpdateHeld(price, timestamp, changeBps, allowedBps)`. All other rejections (quorum, signers, timestamps, price checks) still revert.
2. The next accepted update clears `heldSince` (sets it to 0) and returns `true`.
3. New view `heldSince() returns (uint256)` (0 = nothing held).
4. The vault's deposit and withdraw paths revert while an update is held: `StrategyManager.totalNav()` (used by both) reverts with the existing `StrategyManager__OracleStale()` when `oracle.heldSince() != 0`. No new StrategyManager error is needed. This is an **automatic price-safety revert**, like the stale-oracle one. No role can trigger it, so it is consistent with "withdrawals stay open by design" (F1).
5. The hook's swap path is unchanged. It keeps pricing from the stored state (fail-open; base fee when stale). The held state is reported by the monitor (G4).

## Interface diff (`src/interfaces/IPriceOracle.sol`)

```solidity
event UpdateHeld(uint256 price, uint256 timestamp, uint256 changeBps, uint256 allowedBps);
function update(PriceUpdate calldata u, bytes[] calldata signatures) external returns (bool accepted); // was: no return
function heldSince() external view returns (uint256);
```

`update`'s selector is unchanged (return types are not part of the selector). `PriceOracle__ChangeTooLarge` stays in the interface for `allowedChangeBps` reporting and tests, but `update` no longer reverts with it.

## Affected

- A1 `PriceOracle` (task A4): `heldSince` storage. It must stay within A1's ≤ 2 slots; lane A reports the layout. Gas on the accepted and held paths is reported against A3's receipts, and `read()` must stay ≤ 6k in-cap.
- G1 keeper (`keepers/oracle_updater`): treat `false` as held, keep resubmitting as the bound grows, and alert.
- E1 `StrategyManager.totalNav()`: the held check (E1 acceptance).
- G4 monitor: alert on `UpdateHeld` and while `heldSince != 0`.
- H1/H2 replay: model the held state where the A1 bound would hold an update (it rejected 0 on the fixture days).
- Mocks: `MockPriceOracle` gets `heldSince` (integrator, with the re-tag).
- Threat model: T2 (recovery bound) gains the held-update residual risk and its mitigation.

## Alternatives considered

- Keep reverting, and have the vault read the oracle's latest rejected attempt: no on-chain record of the attempt exists after a revert.
- Shorten `maxOracleAge` for NAV only: still allows a wrong NAV for the whole window.
