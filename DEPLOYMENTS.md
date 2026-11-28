# Deployments — PayGuardEscrow

Network: QDay Aevum Testnet (chain 44005), RPC `https://rpc-test.qday.info`,
explorer https://explorer-test.qday.info. Current deployment: 2026-11-28
(review-hardened v2; the first deployment at
`0xEf2DA54BfA411C5E5F58290ff9E81D8bc9CABeF6` is superseded).

| Item | Value |
| --- | --- |
| PayGuardEscrow | `0x3473e652f8CF8EEd777Bf3Da0B17c2466C998D53` |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` |
| Merchant/deployer | `0xDBc3D9cc98919D775A81AaAf9B358AC061af12D2` |
| Payer | `0xaCD06F2C201C1FE43970e2a669B7F768F6ff5e60` |

## Transactions

| Step | Tx hash |
| --- | --- |
| Deploy PayGuardEscrow | `0x5139b43606eb9bea28d6e1b1825814e8c42ad9d1f71f1252216d11814c5b5421` |
| Register merchant | `0xa8f164cdd4e2220cf8f223cef8290246560ea0b21f886a9886b6f24832dae12a` |
| Create invoice (1 tUSD8) | `0xf4ea3a971a20480c8a81c6441350096e21accbe9f247b609f96b570827972a4f` |
| Approve escrow | `0x21d573a61d6dcadcc03cd3e20082ea6b52037d3051d9ec9a6d8f00663b50d0c3` |
| Confirm payee + pay into escrow | `0x60c2379c4e4f03b8aeee1676aa693874c3d537971ac39d17d14072c3b2b25b90` |
| Mark delivered | `0x9a71ace909fbb1f244a2ac142a0bec0270cf11eb62b41afa8c759f0ef1fb6971` |
| Payer dispute (restarts window) | `0x4b558483b6f56a36146be552ea545cb9d26d92407371c755a69bdaa600a6fbe8` |
| Release to merchant | `0xcb311f7da69e708dafb1bc77af4c93b6aa3fa3eeae7c045dc8b6e8371b18f219` |

Negative case: `confirmAndPay` with a wrong payee name hash reverts with
`PayeeMismatch` (verified by `eth_call` against the live contract before the
real payment).

Final state after the demo flow: invoice state `Released`, merchant tUSD8
balance 5, payer 0, escrow 0. On-chain runtime code contains the tUSD8 and
owner immutables from this source. The Aevum explorer's contract verifier is
not working yet, so this file links the deployed source commit instead.
