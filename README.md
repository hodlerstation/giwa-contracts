# HodlerStation · GIWA Contracts

**Where actions become rewards.** 크립토 프로젝트의 유저 확보 예산을, 실제로 행동한 사람에게 현금화되는 보상과 지워지지 않는 온체인 이력으로 돌려주는 크립토 커뮤니티 [HodlerStation](https://app.hodlerstation.xyz) 의 GIWA 컨트랙트 공개 저장소입니다.

The smart contracts HodlerStation runs on GIWA Sepolia: a USDT-collateralised reward token, soulbound achievement records, and a bridge that lets partners mark mission goals on-chain.

- 라이브 서비스: https://app.hodlerstation.xyz
- 문서: https://docs.hodlerstation.xyz
- 파트너 연동 가이드: https://docs.hodlerstation.xyz/partners/mission-bridge
- GASOK Phase 4 제출 자료: [`reports/`](./reports)

## 배포 주소 · GIWA Sepolia (chainId 91342)

탐색기: https://sepolia-explorer.giwa.io

| 컨트랙트 | 소스 | 역할 | 주소 |
|---|---|---|---|
| HstToken | [src/HstToken.sol](src/HstToken.sol) | 보상 토큰 HST. 계정별 PURCHASED / EARNED / CREDIT 버킷과 lot 관리 | [0x6865Ac0395E9774C8e5C098E8dBB5b94fb7F841A](https://sepolia-explorer.giwa.io/address/0x6865Ac0395E9774C8e5C098E8dBB5b94fb7F841A) |
| HstTreasury | [src/HstTreasury.sol](src/HstTreasury.sol) | USDT 담보 예치·발행·상환. `totalMinted <= totalDeposited` 를 컨트랙트가 강제 | [0xD0ea3B54a639951ddFAf6a13563Ee2c258D4e73b](https://sepolia-explorer.giwa.io/address/0xD0ea3B54a639951ddFAf6a13563Ee2c258D4e73b) |
| HodlerSbt | [src/HodlerSbt.sol](src/HodlerSbt.sol) | 업적 SBT (ERC-721 + ERC-5192, 양도 불가) | [0x6a098224f194a2c9fbe067e92f37adfc14cf246e](https://sepolia-explorer.giwa.io/address/0x6a098224f194a2c9fbe067e92f37adfc14cf246e) |
| HodlerPoints | [src/HodlerPoints.sol](src/HodlerPoints.sol) | 출석·미션·설문 기여의 서명 기록 | [0xdcb66005377cd56d2b5584f63a4bc4cc7ab36307](https://sepolia-explorer.giwa.io/address/0xdcb66005377cd56d2b5584f63a4bc4cc7ab36307) |
| HSP (HodlerPointsToken) | [src/HodlerPointsToken.sol](src/HodlerPointsToken.sol) | 양도 불가 포인트 토큰 | [0x9f757507fc0e069ec316368c0c32fcc3c22f88c4](https://sepolia-explorer.giwa.io/address/0x9f757507fc0e069ec316368c0c32fcc3c22f88c4) |
| HodlerMissionBridge | [src/HodlerMissionBridge.sol](src/HodlerMissionBridge.sol) | 파트너가 목표 달성을 기록하면 미션 자동 승인 | [0x0483bac2fe3ed354c900d46b4467a00b5ba09822](https://sepolia-explorer.giwa.io/address/0x0483bac2fe3ed354c900d46b4467a00b5ba09822) |

`HodlerPointsLegacy.sol` 은 이전 포인트 기록 컨트랙트이며 폐기 수순입니다. `HstOpGate.sol` 은 운영 서명 권한 게이트입니다.

## 서비스와의 연결

```
유저 행동 (GIWA tx · 파트너 목표 달성)
        │  tx 해시 제출 / MissionBridge 기록
        ▼
HodlerStation 서버: 체인에서 직접 검증 → 미션 자동 승인 (같은 tx 재사용 전역 차단)
        │
        ├─▶ HstTreasury / HstToken : 에스크로된 미션 보상을 HST 로 지급 (담보 불변식 유지)
        ├─▶ HodlerSbt              : 조건을 채운 업적을 SBT 로 발행
        └─▶ HodlerPoints / HSP     : 기여 기록과 포인트를 소울바운드로 누적
```

- 미션 보상은 미션을 여는 순간 예산이 에스크로로 묶입니다.
- 서버는 체인을 진실로 두고 DB 를 인덱서 미러로 씁니다. 네트워크(BSC / GIWA)별로 원장이 완전히 분리돼 있습니다.

## 빌드 · 테스트

[Foundry](https://book.getfoundry.sh) 필요. 외부 의존성 없이 `test/utils/MiniTest.sol` 을 포함합니다.

```bash
forge build
forge test        # 8 suites, 164 tests
```

## 배포

```bash
forge script script/Deploy.s.sol --rpc-url $GIWA_RPC_URL --broadcast --private-key $KEY
```

키는 환경변수로만 넘기고 저장소에 넣지 않습니다.

## 범위

이 저장소는 온체인 컨트랙트만 담고 있습니다. 서비스(웹·서버) 코드는 비공개이며, 동작은 라이브 서비스에서 직접 확인할 수 있습니다.
