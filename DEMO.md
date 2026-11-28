# Demo flow — PayGuardEscrow on Aevum testnet

Prerequisites: deployer funded with tQDAY + tUSD8 from the QDay Discord
faucet (`/faucet <address>`), `forge`/`cast` installed.

Addresses: deployer/merchant `0xDBc3D9cc98919D775A81AaAf9B358AC061af12D2`,
payer `0xaCD06F2C201C1FE43970e2a669B7F768F6ff5e60`.

## 1. Deploy

```bash
export RPC=https://rpc-test.qday.info
forge script script/Deploy.s.sol --rpc-url aevum --legacy --broadcast \
  --private-key $(cat .deployer-key)
```

## 2. Fund the payer

Send the payer a little tQDAY for gas and 2 tUSD8 for the demo payment from
the deployer.

## 3. Merchant registers and issues an invoice

```bash
cast send $ESCROW "registerMerchant(bytes32,uint256)" \
  $(cast keccak "acme-store") 500000000 --legacy --rpc-url $RPC \
  --private-key $(cat .deployer-key)

cast send $ESCROW "createInvoice(bytes32,uint256,uint64,uint64,uint64,bytes32)" \
  $(cast keccak "invoice-1") 1000000 $(( $(date +%s) + 86400 )) 172800 86400 \
  $(cast keccak "order-1") --legacy --rpc-url $RPC \
  --private-key $(cat .deployer-key)
```

## 4. Negative case: wrong payee name reverts

```bash
cast send $ESCROW "confirmAndPay(bytes32,bytes32)" \
  $(cast keccak "invoice-1") $(cast keccak "evil-store") \
  --legacy --rpc-url $RPC --private-key $(cat .payer-key)
# expected: PayeeMismatch revert, no tokens move
```

## 5. Payer confirms and pays into escrow

```bash
cast send 0x456569838f1d43009A91ebA4263147Afd7233483 \
  "approve(address,uint256)" $ESCROW 1000000 --legacy --rpc-url $RPC \
  --private-key $(cat .payer-key)

cast send $ESCROW "confirmAndPay(bytes32,bytes32)" \
  $(cast keccak "invoice-1") $(cast keccak "acme-store") \
  --legacy --rpc-url $RPC --private-key $(cat .payer-key)
```

## 6. Delivery and release

```bash
cast send $ESCROW "markDelivered(bytes32)" $(cast keccak "invoice-1") \
  --legacy --rpc-url $RPC --private-key $(cat .deployer-key)

cast send $ESCROW "release(bytes32)" $(cast keccak "invoice-1") \
  --legacy --rpc-url $RPC --private-key $(cat .payer-key)
```

Verify: merchant tUSD8 balance increased by 1, escrow balance is 0, and the
`PayeeConfirmed`, `InvoiceFunded`, `InvoiceDelivered`, `InvoiceReleased`
events are on the explorer.
