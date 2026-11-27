// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { HstTreasury } from "../src/HstTreasury.sol";
import { HstOpGate } from "../src/HstOpGate.sol";

interface VmBroadcastGate {
    function startBroadcast() external;
    function stopBroadcast() external;
    function envAddress(string calldata) external view returns (address);
}

/**
 * HstOpGate 배포 + 배선 (기존 HstTreasury 그대로, 상태 이전 없음).
 *
 * 순서는 docs/onchain-exactly-once-runbook.md 를 따른다. 이 스크립트는 1~2단계만 한다:
 *   1. 관문 배포 (허용 선택자 = 백엔드가 부르는 treasury 함수 6개)
 *   2. treasury.setOperator(관문, true) + 관문.setOperator(HST_OPERATOR, true)
 * operator EOA 의 treasury·token 직접 권한 회수(3단계)는 백엔드 플래그를 켠 뒤 따로 한다.
 *
 * 사용 (GIWA Sepolia, 키는 treasury admin = HST_ADMIN):
 *   HST_TREASURY=0xD0ea3B54a639951ddFAf6a13563Ee2c258D4e73b \
 *   HST_USDT=0xb391db53d9705cb5d63afa6f2b9185403e3e0f6e \
 *   HST_ADMIN=<treasury admin> HST_OPERATOR=<백엔드 operator> \
 *   forge script script/DeployOpGate.s.sol:DeployOpGate --rpc-url $GIWA_RPC_URL --broadcast --private-key <admin key>
 */
contract DeployOpGate {
    VmBroadcastGate constant vm = VmBroadcastGate(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    function run() external returns (address gate) {
        address treasury = vm.envAddress("HST_TREASURY");
        address usdt = vm.envAddress("HST_USDT");
        address admin = vm.envAddress("HST_ADMIN");
        address operator = vm.envAddress("HST_OPERATOR");

        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = HstTreasury.mintPurchasedToUser.selector;
        selectors[1] = HstTreasury.mintCreditToUser.selector;
        selectors[2] = HstTreasury.distributeOrMintEarned.selector;
        selectors[3] = HstTreasury.burnFromUser.selector;
        selectors[4] = HstTreasury.consumeUserHst.selector;
        selectors[5] = HstTreasury.distributeCreditFromFoundation.selector;
        // 관리자 HST 구매(예치 p0 + 담보 민팅 p1, ChainSettlement PURCHASE)도 관문을 거친다.
        selectors[6] = HstTreasury.collateralizedMint.selector;

        vm.startBroadcast();
        HstOpGate _gate = new HstOpGate(admin, treasury, usdt, selectors);
        _gate.setOperator(operator, true);
        HstTreasury(treasury).setOperator(address(_gate), true);
        vm.stopBroadcast();
        return address(_gate);
    }
}
