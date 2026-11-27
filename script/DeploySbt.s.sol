// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { HodlerSbt } from "../src/HodlerSbt.sol";

interface VmBroadcast {
    function startBroadcast() external;
    function stopBroadcast() external;
    function envAddress(string calldata) external view returns (address);
}

/**
 * HodlerSbt (업적 SBT, ERC-5192) 배포 + operator 배선.
 *
 * 사용:
 *   forge script script/DeploySbt.s.sol:DeploySbt \
 *     --rpc-url $GIWA_RPC_URL --broadcast --private-key $KEY \
 *     --verify --verifier blockscout --verifier-url https://sepolia-explorer.giwa.io/api
 *
 * env:
 *   HST_ADMIN : admin/operator 주소 (백엔드 서명자)
 */
contract DeploySbt {
    VmBroadcast constant vm = VmBroadcast(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    function run() external returns (address sbt) {
        address admin = vm.envAddress("HST_ADMIN");

        vm.startBroadcast();
        // 생성자가 admin 을 operator 로 자동 등록 — 배포자 ≠ admin 이어도 추가 배선 불필요.
        HodlerSbt _sbt = new HodlerSbt(admin, "https://app.hodlerstation.xyz/api/sbt/");
        vm.stopBroadcast();

        return address(_sbt);
    }
}
