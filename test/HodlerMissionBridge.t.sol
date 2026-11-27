// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { MiniTest } from "./utils/MiniTest.sol";
import { HodlerMissionBridge } from "../src/HodlerMissionBridge.sol";

contract HodlerMissionBridgeTest is MiniTest {
    HodlerMissionBridge internal bridge;
    address internal partner = address(0xA11CE);
    address internal otherPartner = address(0xB0B);
    address internal gameServer = address(0x5E2E);
    address internal userWallet = address(0xCAFE);
    address internal userWallet2 = address(0xF00D);
    bytes32 internal goalId;

    function setUp() public {
        bridge = new HodlerMissionBridge();
        vm.prank(partner);
        goalId = bridge.registerGoal("invite-5-friends");
    }

    // ── 목표 등록 ──

    function test_registerGoalStoresOwnerAndMatchesPrecomputedId() public view {
        (address owner, string memory name) = bridge.goals(goalId);
        assertEq(owner, partner);
        assertTrue(
            keccak256(bytes(name)) == keccak256(bytes("invite-5-friends"))
        );
        assertEq(
            uint256(bridge.goalIdFor(partner, "invite-5-friends")),
            uint256(goalId)
        );
    }

    function test_registerGoalRejectsDuplicate() public {
        vm.prank(partner);
        vm.expectRevert();
        bridge.registerGoal("invite-5-friends");
    }

    function test_registerGoalRejectsEmptyName() public {
        vm.prank(partner);
        vm.expectRevert();
        bridge.registerGoal("");
    }

    /**
     * 네임스페이스 격리. 두 파트너가 같은 이름을 써도 서로 다른 목표이고,
     * 남의 목표에는 기록할 수 없다. 이 장부가 승인 절차 없이 굴러가는 근거다.
     */
    function test_sameNameFromDifferentPartnersIsADifferentGoal() public {
        vm.prank(otherPartner);
        bytes32 otherGoal = bridge.registerGoal("invite-5-friends");
        assertFalse(otherGoal == goalId);

        vm.prank(otherPartner);
        vm.expectRevert();
        bridge.markCompleted(goalId, userWallet);
    }

    // ── 달성 기록 ──

    function test_ownerCanMarkCompleted() public {
        assertFalse(bridge.isCompleted(goalId, userWallet));
        vm.prank(partner);
        bridge.markCompleted(goalId, userWallet);
        assertTrue(bridge.isCompleted(goalId, userWallet));
        assertTrue(bridge.completedAt(goalId, userWallet) != 0);
    }

    function test_strangerCannotMarkCompleted() public {
        vm.prank(address(0xDEAD));
        vm.expectRevert();
        bridge.markCompleted(goalId, userWallet);
    }

    function test_markingOnUnregisteredGoalReverts() public {
        vm.prank(partner);
        vm.expectRevert();
        bridge.markCompleted(keccak256("never-registered"), userWallet);
    }

    /** 재기록은 revert 하지 않고 건너뛴다. 최초 달성 시각이 덮어써지지 않아야 한다. */
    function test_repeatedMarkKeepsFirstTimestampAndDoesNotRevert() public {
        vm.prank(partner);
        bridge.markCompleted(goalId, userWallet);
        uint64 first = bridge.completedAt(goalId, userWallet);

        vm.warp(block.timestamp + 1 days);
        vm.prank(partner);
        bridge.markCompleted(goalId, userWallet);

        assertEq(uint256(bridge.completedAt(goalId, userWallet)), uint256(first));
    }

    function test_batchMarksEveryWalletAndSurvivesDuplicates() public {
        vm.prank(partner);
        bridge.markCompleted(goalId, userWallet);

        address[] memory wallets = new address[](3);
        wallets[0] = userWallet; // 이미 달성 — 건너뛰되 전체를 되돌리지 않는다
        wallets[1] = userWallet2;
        wallets[2] = address(0); // 빈 주소도 배치를 깨지 않는다

        vm.prank(partner);
        bridge.markCompletedBatch(goalId, wallets);

        assertTrue(bridge.isCompleted(goalId, userWallet));
        assertTrue(bridge.isCompleted(goalId, userWallet2));
        assertFalse(bridge.isCompleted(goalId, address(0)));
    }

    // ── 대리 기록자 ──

    function test_attesterCanMarkUntilRevoked() public {
        vm.prank(partner);
        bridge.setAttester(goalId, gameServer, true);

        vm.prank(gameServer);
        bridge.markCompleted(goalId, userWallet);
        assertTrue(bridge.isCompleted(goalId, userWallet));

        vm.prank(partner);
        bridge.setAttester(goalId, gameServer, false);

        vm.prank(gameServer);
        vm.expectRevert();
        bridge.markCompleted(goalId, userWallet2);
    }

    function test_onlyOwnerCanSetAttester() public {
        vm.prank(otherPartner);
        vm.expectRevert();
        bridge.setAttester(goalId, gameServer, true);
    }

    /** 키가 유출돼 attester 를 끊어도 이미 남은 기록은 취소되지 않는다. */
    function test_revokingAttesterKeepsPastCompletions() public {
        vm.prank(partner);
        bridge.setAttester(goalId, gameServer, true);
        vm.prank(gameServer);
        bridge.markCompleted(goalId, userWallet);

        vm.prank(partner);
        bridge.setAttester(goalId, gameServer, false);

        assertTrue(bridge.isCompleted(goalId, userWallet));
    }

    // ── 소유권 이전 ──

    function test_transferGoalOwnerMovesWriteRights() public {
        vm.prank(partner);
        bridge.transferGoalOwner(goalId, otherPartner);

        (address owner, ) = bridge.goals(goalId);
        assertEq(owner, otherPartner);

        vm.prank(otherPartner);
        bridge.markCompleted(goalId, userWallet);
        assertTrue(bridge.isCompleted(goalId, userWallet));

        vm.prank(partner);
        vm.expectRevert();
        bridge.markCompleted(goalId, userWallet2);
    }

    /**
     * 소유권이 넘어가면 구 owner 가 심어둔 대리 기록자도 같이 끊긴다.
     * 안 끊으면 옛 게임 서버 키가 새 owner 의 목표에 계속 기록할 수 있고,
     * 새 owner 는 매핑을 열거할 수 없어 무엇을 끊어야 할지도 모른다.
     */
    function test_transferGoalOwnerRevokesInheritedAttesters() public {
        vm.prank(partner);
        bridge.setAttester(goalId, gameServer, true);
        assertTrue(bridge.isAttester(goalId, gameServer));

        vm.prank(partner);
        bridge.transferGoalOwner(goalId, otherPartner);

        assertFalse(bridge.isAttester(goalId, gameServer));
        vm.prank(gameServer);
        vm.expectRevert();
        bridge.markCompleted(goalId, userWallet);
    }

    function test_batchRejectsOversizedInput() public {
        address[] memory wallets = new address[](201);
        for (uint256 i = 0; i < wallets.length; i++) {
            wallets[i] = address(uint160(i + 1));
        }
        vm.prank(partner);
        vm.expectRevert();
        bridge.markCompletedBatch(goalId, wallets);
    }

    function test_transferGoalOwnerRejectsZeroAndStranger() public {
        vm.prank(partner);
        vm.expectRevert();
        bridge.transferGoalOwner(goalId, address(0));

        vm.prank(otherPartner);
        vm.expectRevert();
        bridge.transferGoalOwner(goalId, otherPartner);
    }
}
