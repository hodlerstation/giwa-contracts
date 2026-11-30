# HodlerStation · GIWA Contracts

**Where actions become rewards.** On [HodlerStation](https://app.hodlerstation.xyz), crypto projects spend their budgets to get real users, creators run fan communities with their own tokens and SBTs, and users get paid for taking part. Rewards are paid in HST, a USDT-backed token, and the record stays on GIWA. This repository holds the contracts HodlerStation runs on GIWA Sepolia.

- Live service: https://app.hodlerstation.xyz
- Docs: https://docs.hodlerstation.xyz
- Partner integration guide: https://docs.hodlerstation.xyz/partners/mission-bridge
- GASOK Phase 4 submission: [`reports/`](./reports) (English, with Korean copies marked `_KO`)

## Why HodlerStation

Compared with quest and points platforms such as Galxe, Zealy, Layer3 and TaskOn. On those, projects ask and users answer. On HodlerStation anyone can open a mission, not just projects: projects get real participants and pay only for completed missions, creators reward their fans with their own tokens and SBTs and co-host missions, and users get paid and can open missions of their own.

1. **Rewards are backed.** HST can only be minted against deposited USDT, and the HstTreasury contract on GIWA won't mint more than has been deposited. A mission's reward is locked the moment it goes live, so it can't disappear after people take part, and whatever isn't paid out goes back to the mission owner when the mission closes.
2. **Creators run their own economy.** A creator can issue their own token and their own SBTs, set rules that hand SBTs out automatically (for example to everyone who finishes a mission or holds enough of their token), and pay mission rewards in HST, their token, SBTs or a mix of them.
3. **Creators can team up.** Several creators can pool HST and their own tokens into one joint mission. If it is refunded, each co-host gets back their share.
4. **More than missions.** Surveys, tasks, attendance check-ins, raffles and avatars with wearables give people a reason to come back between missions.
5. **SBTs come with perks.** Mission completions, attendance and survey answers are recorded on GIWA as non-transferable SBTs (ERC-5192) and HSP points, and each SBT can carry its own benefit. OG SBT holders, for example, pay 50% less in platform fees.
6. **Onchain proof and zero-API partners.** For actions on GIWA, a user submits the transaction hash and we check the chain directly and approve it on the spot; a transaction can't be used twice. Partners only record goal completion on the MissionBridge contract. The game Siegekin opened a four-step mission series this way, and 21 completions were approved with no manual review.

Under the hood, our settlement engine saves every signed transaction before sending it, fills nonce gaps on its own and never sends the same onchain write twice. In September we let a wave of automated sign-ups run as a live stress test instead of blocking it; the engine handled it, and we have sent 4,855,666 transactions to GIWA so far (as of November 29, 2026).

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
