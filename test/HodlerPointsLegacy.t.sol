// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { MiniTest } from "./utils/MiniTest.sol";
import { HodlerPointsLegacy } from "../src/HodlerPointsLegacy.sol";

contract HodlerPointsLegacyTest is MiniTest {
    // 테스트 대상 이벤트 재선언 — vm.expectEmit 비교용 (forge 표준 패턴).
    event UserCheckIn(address indexed user, bytes32 indexed season, uint256 slot);
    event UserAttest(address indexed user, bytes32 indexed action, bytes32 refId);

    HodlerPointsLegacy internal points;
    address internal admin = address(0xA11CE);
    address internal operator = address(this);
    address internal stranger = address(0xBEEF);
    bytes32 internal acct = keccak256("user-cuid-1");
    bytes32 internal acct2 = keccak256("user-cuid-2");
    bytes32 internal seasonS1 = bytes32(bytes("GIWA_S1"));
    bytes32 internal seasonS2 = bytes32(bytes("GIWA_S2"));
    bytes32 internal noSeason = bytes32(0);
    bytes32 internal policyAttendance = bytes32(bytes("ATTENDANCE"));
    bytes32 internal policyMint = bytes32(bytes("MINT_HST"));
    bytes32 internal ref = keccak256("2026-08-26-H0");

    function setUp() public {
        points = new HodlerPointsLegacy(admin);
        vm.prank(admin);
        points.setOperator(operator, true);
    }

    // ── record ──
    function test_recordAccumulates() public {
        points.record(acct, seasonS1, policyAttendance, 100, ref);
        assertEq(points.totalOf(acct), 100);
        assertEq(points.seasonTotalOf(seasonS1, acct), 100);
        assertEq(points.totalRecords(), 1);
        assertEq(points.totalPoints(), 100);

        points.record(acct, seasonS1, policyMint, 50, keccak256("swap-1"));
        assertEq(points.totalOf(acct), 150);
        assertEq(points.seasonTotalOf(seasonS1, acct), 150);
        assertEq(points.totalRecords(), 2);
        assertEq(points.totalPoints(), 150);
    }

    function test_recordIsolatesSeasons() public {
        points.record(acct, seasonS1, policyAttendance, 100, ref);
        points.record(acct, seasonS2, policyAttendance, 40, keccak256("s2-ref"));
        assertEq(points.totalOf(acct), 140);
        assertEq(points.seasonTotalOf(seasonS1, acct), 100);
        assertEq(points.seasonTotalOf(seasonS2, acct), 40);
    }

    function test_recordZeroSeasonAllowed() public {
        // 활성 시즌 없는 적립 — season = bytes32(0) 버킷에 누적.
        points.record(acct, noSeason, policyAttendance, 30, ref);
        assertEq(points.totalOf(acct), 30);
        assertEq(points.seasonTotalOf(noSeason, acct), 30);
        assertEq(points.seasonTotalOf(seasonS1, acct), 0);
    }

    function test_recordIsolatesAccounts() public {
        points.record(acct, seasonS1, policyAttendance, 100, ref);
        points.record(acct2, seasonS1, policyAttendance, 30, ref);
        assertEq(points.totalOf(acct), 100);
        assertEq(points.totalOf(acct2), 30);
        assertEq(points.seasonTotalOf(seasonS1, acct), 100);
        assertEq(points.seasonTotalOf(seasonS1, acct2), 30);
    }

    function test_recordByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert();
        points.record(acct, seasonS1, policyAttendance, 100, ref);
    }

    function test_recordZeroAmountReverts() public {
        vm.expectRevert();
        points.record(acct, seasonS1, policyAttendance, 0, ref);
    }

    function test_recordZeroAccountReverts() public {
        vm.expectRevert();
        points.record(bytes32(0), seasonS1, policyAttendance, 1, ref);
    }

    function test_recordZeroPolicyReverts() public {
        vm.expectRevert();
        points.record(acct, seasonS1, bytes32(0), 1, ref);
    }

    // ── checkIn (유저 지갑 — permissionless) ──
    function test_checkInSucceedsAndStoresSlot() public {
        vm.warp(1_700_002_800); // slot = 472223
        address user = address(0xCAFE);
        vm.prank(user);
        points.checkIn(seasonS1);
        assertEq(points.lastCheckInSlot(user), 1_700_002_800 / 1 hours);
    }

    function test_checkInEmitsEventFields() public {
        vm.warp(1_700_002_800);
        address user = address(0xCAFE);
        vm.expectEmit(true, true, false, true);
        emit UserCheckIn(user, seasonS1, 1_700_002_800 / 1 hours);
        vm.prank(user);
        points.checkIn(seasonS1);
    }

    function test_checkInSameSlotReverts() public {
        vm.warp(1_700_002_800);
        address user = address(0xCAFE);
        vm.prank(user);
        points.checkIn(seasonS1);
        // 같은 slot 내 재호출 (59분 후) — revert
        vm.warp(1_700_002_800 + 59 minutes);
        vm.prank(user);
        vm.expectRevert(bytes("already checked in"));
        points.checkIn(seasonS1);
    }

    function test_checkInNextSlotSucceeds() public {
        vm.warp(1_700_002_800);
        address user = address(0xCAFE);
        vm.prank(user);
        points.checkIn(seasonS1);
        vm.warp(1_700_002_800 + 1 hours);
        vm.prank(user);
        points.checkIn(noSeason); // 시즌 밖(bytes32 zero)도 허용
        assertEq(points.lastCheckInSlot(user), (1_700_002_800 + 1 hours) / 1 hours);
    }

    function test_checkInIsolatedPerWallet() public {
        vm.warp(1_700_002_800);
        vm.prank(address(0xCAFE));
        points.checkIn(seasonS1);
        // 다른 지갑은 같은 slot 에서도 체크인 가능
        vm.prank(address(0xD00D));
        points.checkIn(seasonS1);
        assertEq(points.lastCheckInSlot(address(0xCAFE)), points.lastCheckInSlot(address(0xD00D)));
    }

    // ── attest (유저 지갑 — permissionless, v3) ──
    function test_attestMarksKeyUsed() public {
        address user = address(0xCAFE);
        bytes32 action = bytes32(bytes("MISSION_JOIN"));
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(user);
        points.attest(action, refId);
        assertTrue(points.attestUsed(keccak256(abi.encodePacked(user, action, refId))));
    }

    function test_attestEmitsEventFields() public {
        address user = address(0xCAFE);
        bytes32 action = bytes32(bytes("SURVEY_SUBMIT"));
        bytes32 refId = keccak256("survey-cuid-1");
        vm.expectEmit(true, true, false, true);
        emit UserAttest(user, action, refId);
        vm.prank(user);
        points.attest(action, refId);
    }

    function test_attestReuseReverts() public {
        address user = address(0xCAFE);
        bytes32 action = bytes32(bytes("MISSION_COMPLETE"));
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(user);
        points.attest(action, refId);
        vm.prank(user);
        vm.expectRevert(bytes("already attested"));
        points.attest(action, refId);
    }

    function test_attestDifferentRefIdAllowed() public {
        address user = address(0xCAFE);
        bytes32 action = bytes32(bytes("SWAP_CONVERT"));
        vm.prank(user);
        points.attest(action, keccak256("nonce-1"));
        vm.prank(user);
        points.attest(action, keccak256("nonce-2"));
        assertTrue(points.attestUsed(keccak256(abi.encodePacked(user, action, keccak256("nonce-2")))));
    }

    function test_attestDifferentActionAllowed() public {
        address user = address(0xCAFE);
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(user);
        points.attest(bytes32(bytes("MISSION_JOIN")), refId);
        vm.prank(user);
        points.attest(bytes32(bytes("MISSION_COMPLETE")), refId);
    }

    function test_attestIsolatedPerWallet() public {
        bytes32 action = bytes32(bytes("MISSION_JOIN"));
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(address(0xCAFE));
        points.attest(action, refId);
        // 다른 지갑은 같은 (action, refId) 도 attest 가능 (key 에 msg.sender 포함)
        vm.prank(address(0xD00D));
        points.attest(action, refId);
    }

    // ── roles ──
    function test_adminIsOperatorByDefault() public {
        vm.prank(admin);
        points.record(acct, seasonS1, policyAttendance, 1, ref);
        assertEq(points.totalOf(acct), 1);
    }

    function test_setOperatorByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert();
        points.setOperator(stranger, true);
    }

    function test_disabledOperatorReverts() public {
        vm.prank(admin);
        points.setOperator(operator, false);
        vm.expectRevert();
        points.record(acct, seasonS1, policyAttendance, 1, ref);
    }

    function test_transferAdmin() public {
        vm.prank(admin);
        points.transferAdmin(stranger);
        assertEq(points.admin(), stranger);
        vm.prank(stranger);
        points.setOperator(stranger, true);
        vm.prank(stranger);
        points.record(acct, seasonS1, policyAttendance, 5, ref);
        assertEq(points.totalOf(acct), 5);
    }
}
