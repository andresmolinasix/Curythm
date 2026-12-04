# DEMO vault-lite (2026-12-03, demo mode; lane E takes over through the normal process)

- DEMO: `src/CuratedVault.sol` vault-lite: OZ ERC-4626 over `strategy.totalNav()`, 10 bps haircut against the
  caller (deposit/mint at NAV·1.001, withdraw/redeem at NAV·0.999, selected by rounding direction), decimals
  offset 6, deposits forwarded to the strategy + `onDeposit`, withdrawals via `payWithdrawal`, max* capped at the
  strategy's idle USDC and 0 while the NAV guard trips, depositCap, bufferTargetBps [1000, 2000], maxQueueDelay
  [1 h, 24 h], setDepositsPaused (timelock or Guardian), revokeKeeper (Guardian, revoke only).

Not done (for lane E): redeem queue (requestRedeem/processQueue/claim/isOverdue revert `CuratedVault__NotImplemented`;
queue views return empty values), dead shares at deployment, invariants, gas tests, coverage review. NAV
staleness/guard reverts propagate from the strategy unchanged.
