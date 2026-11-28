# PayGuardEscrow

Stablecoin invoice payments on QDay Aevum testnet with confirmation of payee,
escrowed release, and payer-side spending controls.

Built for the **Aevum Builder Challenge #1** (DoraHacks). One end-to-end flow:
a merchant registers a payee profile, issues an invoice, the payer confirms
the payee on-chain and pays into escrow, and funds are released after delivery
or refunded if delivery never happens.

## The problem

Stablecoin payments fail in predictable ways: the payer sends to a look-alike
address, pays the wrong amount, or pays upfront and the seller disappears.
Plain transfers have no confirmation step, no escrow, and no spending limits.
PayGuardEscrow adds all three without a custodian.

## How it works

```
Merchant registers payee profile (name hash + payout address)
        │
Merchant creates invoice (amount, pay-by, delivery deadline, dispute window)
        │
Payer confirms payee name hash ── mismatch ──► revert, nothing moves
        │
Payer policy checks (per-payment cap, daily cap, optional allowlist)
        │
tUSD8 moves payer ──► escrow
        │
Merchant marks delivered ──► payer releases, or merchant claims
        │                      after the dispute window
        └── no delivery by deadline ──► payer refunded
```

Safety controls:

- **Confirmation of payee.** The payer must present the merchant's registered
  name hash; a mismatch reverts before any token moves. The registry lives in
  the contract because QDay's ERC-8004 registry is not open for this challenge.
- **Escrow, not direct payment.** Funds sit in the contract until delivery is
  confirmed or the dispute window passes.
- **Payer caps.** Per-payment and daily caps plus an optional merchant
  allowlist bound the damage from a compromised or careless payer key.
- **Merchant invoice ceiling.** A merchant cannot issue an invoice above its
  registered maximum.
- **Replay-proof invoices.** Each invoice id can be funded once; state
  transitions are one-way.
- **Pause switch.** The owner can pause new payments; releases and refunds
  always remain available so escrowed funds can never be trapped.

## Network

| Item | Value |
| --- | --- |
| Chain | QDay Aevum Testnet (44005) |
| RPC | `https://rpc-test.qday.info` |
| Explorer | https://explorer-test.qday.info |
| Token | tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals) |
| EVM | Shanghai (`evm_version = "shanghai"` in `foundry.toml`) |

Deployment addresses and transaction hashes are recorded in
[`DEPLOYMENTS.md`](DEPLOYMENTS.md) once deployed. The Aevum explorer's
contract verifier is not working yet, so the deployed commit is linked there
instead.

## Run it

```bash
forge test        # 14 tests: full flow, payee mismatch, caps, allowlist,
                  # expiry, refund, dispute-window claim + dispute restart,
                  # pause, double-pay, immutable payee registration
```

Deploy to Aevum testnet (legacy transactions, per the starter kit):

```bash
forge script script/Deploy.s.sol --rpc-url aevum --legacy --broadcast
```

Then run the demo flow in [`DEMO.md`](DEMO.md): register a merchant, create
an invoice, confirm and pay, mark delivered, release — and the negative
cases (wrong payee name, over-cap payment) reverting on-chain.

## Architecture

- `src/PayGuardEscrow.sol` — merchant registry, payer policies, invoice
  escrow state machine.
- `src/MockUSD8.sol` — local-only 6-decimal test token (never deployed to
  Aevum; the real tUSD8 is used there).
- `test/PayGuardEscrow.t.sol` — Foundry tests covering every rule above.
- `script/Deploy.s.sol` — deploys against the real tUSD8.

## Limitations

Escrow release relies on the payer confirming delivery or the dispute window
expiring; there is no arbitrator for disputed quality. Name hashes are
self-registered, so confirmation of payee proves consistency with the
registered profile, not real-world identity. Both are deliberate scope
choices for a testnet payment flow.
