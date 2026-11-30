# HodlerStation · GIWA Contracts

**Where actions become rewards.** [HodlerStation](https://app.hodlerstation.xyz) is a crypto community that takes the marketing budgets of crypto projects and pays them out to the users who actually take part, as rewards they can cash out and as onchain records of what they did. This repository holds the contracts HodlerStation runs on GIWA Sepolia.

- Live service: https://app.hodlerstation.xyz
- Docs: https://docs.hodlerstation.xyz
- Partner integration guide: https://docs.hodlerstation.xyz/partners/mission-bridge
- GASOK Phase 4 submission: [`reports/`](./reports) (English, with Korean copies marked `_KO`)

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
