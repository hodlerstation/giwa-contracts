# HodlerStation · GIWA Contracts

**Where actions become rewards.** [HodlerStation](https://app.hodlerstation.xyz) is a crypto community that takes the marketing budgets of crypto projects and pays them out to the users who actually take part, as rewards they can cash out and as onchain records of what they did. This repository holds the contracts HodlerStation runs on GIWA Sepolia.

- Live service: https://app.hodlerstation.xyz
- Docs: https://docs.hodlerstation.xyz
- Partner integration guide: https://docs.hodlerstation.xyz/partners/mission-bridge
- GASOK Phase 4 submission: [`reports/`](./reports) (English, with Korean copies marked `_KO`)

## Why HodlerStation

Compared with quest and points platforms such as Galxe, Zealy, Layer3 and TaskOn.

1. **Rewards backed by USDT.** HST can only be minted against deposited USDT, and the HstTreasury contract on GIWA prevents minting more than has been deposited. Mission rewards are locked when the mission is created, so a reward cannot disappear after a user has taken part. Most quest platforms hand out points whose value is decided later.
2. **Automatic approval for onchain missions.** For actions on GIWA, a user submits the transaction hash and our server checks the chain directly and approves it on the spot. We support any transaction, ERC-20 transfers and GIWA bridge deposits, and a transaction that has been used once cannot be reused for any other mission. Partners only need to record goal completion on the MissionBridge contract, with no API integration. The game Siegekin opened a four-step mission series this way, and 21 completions were approved with no manual review.
3. **Contributions that stay in the wallet.** Mission completions, attendance and survey answers are recorded on GIWA as non-transferable SBTs (ERC-5192) and the HSP points token. Projects can find long-term contributors just by looking at a wallet's history.
4. **Small enough to start with.** A mission can be opened with a reward of 1 HST and 10 participants, so early projects and individual creators can use it without a large budget. Creators can also issue their own tokens and SBTs to run their communities.
5. **Proven under heavy traffic.** We treated a wave of automated sign-ups in September as a live stress test and built a settlement engine that handled it. It saves signed transactions before sending, fills nonce gaps automatically and never sends the same onchain write twice. No mint request has ended in final failure since September 16, and the 3.71 million GIWA transactions we sent in October and November had an onchain success rate of 99.86%. We have sent 4,855,666 transactions to GIWA in total (as of November 29, 2026).

## Deployed contracts · GIWA Sepolia (chainId 91342)

Explorer: https://sepolia-explorer.giwa.io. All six contracts are source-verified on Blockscout.

| Contract | Source | Role | Address |
|---|---|---|---|
| HstToken | [src/HstToken.sol](src/HstToken.sol) | HST reward token. Tracks PURCHASED / EARNED / CREDIT buckets and lots per account | [0x6865Ac0395E9774C8e5C098E8dBB5b94fb7F841A](https://sepolia-explorer.giwa.io/address/0x6865Ac0395E9774C8e5C098E8dBB5b94fb7F841A) |
| HstTreasury | [src/HstTreasury.sol](src/HstTreasury.sol) | USDT deposits, minting and redemption. The contract enforces `totalMinted <= totalDeposited` | [0xD0ea3B54a639951ddFAf6a13563Ee2c258D4e73b](https://sepolia-explorer.giwa.io/address/0xD0ea3B54a639951ddFAf6a13563Ee2c258D4e73b) |
| HodlerSbt | [src/HodlerSbt.sol](src/HodlerSbt.sol) | Achievement SBT (ERC-721 + ERC-5192, non-transferable) | [0x6a098224f194a2c9fbe067e92f37adfc14cf246e](https://sepolia-explorer.giwa.io/address/0x6a098224f194a2c9fbe067e92f37adfc14cf246e) |
| HodlerPoints | [src/HodlerPoints.sol](src/HodlerPoints.sol) | Signed records of attendance, missions and surveys | [0xdcb66005377cd56d2b5584f63a4bc4cc7ab36307](https://sepolia-explorer.giwa.io/address/0xdcb66005377cd56d2b5584f63a4bc4cc7ab36307) |
| HSP (HodlerPointsToken) | [src/HodlerPointsToken.sol](src/HodlerPointsToken.sol) | Non-transferable points token | [0x9f757507fc0e069ec316368c0c32fcc3c22f88c4](https://sepolia-explorer.giwa.io/address/0x9f757507fc0e069ec316368c0c32fcc3c22f88c4) |
| HodlerMissionBridge | [src/HodlerMissionBridge.sol](src/HodlerMissionBridge.sol) | Partners record goal completion and the mission is approved automatically | [0x0483bac2fe3ed354c900d46b4467a00b5ba09822](https://sepolia-explorer.giwa.io/address/0x0483bac2fe3ed354c900d46b4467a00b5ba09822) |

`HodlerPointsLegacy.sol` is the previous points record contract and is being retired. `HstOpGate.sol` gates operator signing rights.

## How it connects to the service

```
User action (GIWA transaction or partner goal)
        │  transaction hash / MissionBridge record
        ▼
HodlerStation server: reads the chain and approves the mission
(a transaction can only be used once across all missions)
        │
        ├─▶ HstTreasury / HstToken : pays the escrowed mission reward in HST (collateral rule holds)
        ├─▶ HodlerSbt              : issues an SBT when an achievement is reached
        └─▶ HodlerPoints / HSP     : records contributions and points as soulbound records
```

- A mission's reward budget is locked in escrow when the mission is created.
- The server treats the chain as the source of truth and uses its database as an indexed mirror. The GIWA ledger is kept fully separate from other networks.

## Build and test

Requires [Foundry](https://book.getfoundry.sh). No external dependencies; `test/utils/MiniTest.sol` is included.

```bash
forge build
forge test        # 8 suites, 164 tests
```

## Deploy

```bash
forge script script/Deploy.s.sol --rpc-url $GIWA_RPC_URL --broadcast --private-key $KEY
```

Pass keys only through environment variables. Never commit them.

## Scope

This repository contains the onchain contracts only. The web and server code is private; you can see how it behaves on the live service.
