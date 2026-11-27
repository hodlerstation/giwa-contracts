// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { MiniTest } from "./utils/MiniTest.sol";
import { HodlerPoints } from "../src/HodlerPoints.sol";
import { HodlerPointsToken } from "../src/HodlerPointsToken.sol";

contract HodlerPointsTest is MiniTest {
    // 테스트 대상 이벤트 재선언 — vm.expectEmit 비교용 (forge 표준 패턴).
    event PointAwarded(
        bytes32 indexed accountId,
        bytes32 indexed season,
        bytes32 indexed policyCode,
        uint256 amount,
        bytes32 refId
    );
    event Transfer(address indexed from, address indexed to, uint256 value);
    event AwardSkipped(bytes32 indexed refKey, bytes32 reason);
    event BatchAwarded(uint256 awarded, uint256 skipped, uint256 totalAmount);
    event UserCheckIn(address indexed user, bytes32 indexed season, uint256 slot);
    event UserAttest(address indexed user, bytes32 indexed action, bytes32 refId);

    HodlerPoints internal points;
    HodlerPointsToken internal token;

    address internal admin = address(0xA11CE);
    address internal operator = address(this);
    address internal stranger = address(0xBEEF);

    address internal walletA = address(0xCAFE);
    address internal walletB = address(0xD00D);

    bytes32 internal acct = keccak256("user-cuid-1");
    bytes32 internal acct2 = keccak256("user-cuid-2");
    bytes32 internal seasonS1 = bytes32(bytes("GIWA_S1"));
    bytes32 internal seasonS2 = bytes32(bytes("GIWA_S2"));
    bytes32 internal noSeason = bytes32(0);
    bytes32 internal policyAttendance = bytes32(bytes("ATTENDANCE"));
    bytes32 internal policyMint = bytes32(bytes("MINT_HST"));
    bytes32 internal ref = keccak256("2026-08-26-H0");

    function setUp() public {
        token = new HodlerPointsToken(admin);
        points = new HodlerPoints(admin, address(token));
        vm.prank(admin);
        points.setOperator(operator, true);
        // v4 가 토큰 민팅을 대행하려면 토큰의 operator 로 등록돼야 한다 (배포 절차와 동일).
        vm.prank(admin);
        token.setOperator(address(points), true);
    }

    // ─── helpers ──────────────────────────────────────────────
    function _award(
        bytes32 accountId,
        address wallet,
        bytes32 season,
        bytes32 policyCode,
        uint256 amount,
        bytes32 refId
    ) internal pure returns (HodlerPoints.Award memory) {
        return
            HodlerPoints.Award({
                accountId: accountId,
                wallet: wallet,
                season: season,
                policyCode: policyCode,
                amount: amount,
                refId: refId
            });
    }

    function _one(HodlerPoints.Award memory a)
        internal
        pure
        returns (HodlerPoints.Award[] memory items)
    {
        items = new HodlerPoints.Award[](1);
        items[0] = a;
    }

    // ─── awardBatch — 정상 경로 ────────────────────────────────
    function test_batchRecordsAndMintsAll() public {
        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](3);
        items[0] = _award(acct, walletA, seasonS1, policyAttendance, 100, ref);
        items[1] = _award(acct, walletA, seasonS1, bytes32(bytes("STREAK_BONUS")), 30, keccak256("s-1"));
        items[2] = _award(acct2, walletB, seasonS1, policyMint, 50, keccak256("swap-1"));

        points.awardBatch(items);

        assertEq(points.totalOf(acct), 130);
        assertEq(points.totalOf(acct2), 50);
        assertEq(points.seasonTotalOf(seasonS1, acct), 130);
        assertEq(points.totalRecords(), 3);
        assertEq(points.totalPoints(), 180);
        // HSP 민팅도 같은 tx 에서 수행됨
        assertEq(token.balanceOf(walletA), 130);
        assertEq(token.balanceOf(walletB), 50);
        assertEq(token.totalSupply(), 180);
    }

    function test_batchOfMaxSizeSucceeds() public {
        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](100);
        for (uint256 i; i < 100; i++) {
            items[i] = _award(
                keccak256(abi.encodePacked("u", i)),
                address(uint160(0x1000 + i)),
                seasonS1,
                policyAttendance,
                1,
                bytes32(i + 1)
            );
        }
        points.awardBatch(items);
        assertEq(points.totalRecords(), 100);
        assertEq(points.totalPoints(), 100);
        assertEq(token.totalSupply(), 100);
    }

    function test_batchOverMaxReverts() public {
        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](101);
        for (uint256 i; i < 101; i++) {
            items[i] = _award(acct, walletA, seasonS1, policyAttendance, 1, bytes32(i + 1));
        }
        vm.expectRevert(bytes("HPTS: batch too large"));
        points.awardBatch(items);
    }

    function test_emptyBatchReverts() public {
        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](0);
        vm.expectRevert(bytes("HPTS: empty batch"));
        points.awardBatch(items);
    }

    function test_batchByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert(bytes("HPTS: not operator"));
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 1, ref)));
    }

    // ─── awardBatch — skip 경로 (revert 하지 않는다) ────────────
    function test_batchSkipsDuplicateRefIdAcrossTxs() public {
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
        // 같은 (accountId, policyCode, refId) 재시도 — revert 없이 skip
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));

        assertEq(points.totalOf(acct), 100, "duplicate must not double-credit");
        assertEq(points.totalRecords(), 1);
        assertEq(token.balanceOf(walletA), 100, "duplicate must not double-mint");
    }

    function test_batchSkipsDuplicateRefIdWithinSameBatch() public {
        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](2);
        items[0] = _award(acct, walletA, seasonS1, policyAttendance, 100, ref);
        items[1] = _award(acct, walletA, seasonS1, policyAttendance, 100, ref);
        points.awardBatch(items);
        assertEq(points.totalOf(acct), 100);
        assertEq(points.totalRecords(), 1);
    }

    function test_batchSkipDoesNotBlockOtherItems() public {
        // 사전에 소진된 refId 하나를 섞어도 나머지는 정상 처리 (재시도 폭풍 방지의 핵심).
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));

        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](4);
        items[0] = _award(acct, walletA, seasonS1, policyAttendance, 100, ref); // dup-ref → skip
        items[1] = _award(bytes32(0), walletA, seasonS1, policyAttendance, 5, keccak256("x1")); // zero-account
        items[2] = _award(acct2, walletB, seasonS1, bytes32(0), 5, keccak256("x2")); // zero-policy
        items[3] = _award(acct2, walletB, seasonS1, policyMint, 40, keccak256("ok")); // 정상

        points.awardBatch(items);

        assertEq(points.totalOf(acct2), 40);
        assertEq(points.totalOf(acct), 100);
        assertEq(points.totalRecords(), 2);
        assertEq(token.balanceOf(walletB), 40);
    }

    function test_batchSkipsZeroAmount() public {
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 0, ref)));
        assertEq(points.totalRecords(), 0);
        assertEq(points.totalPoints(), 0);
        // 멱등 키도 태우지 않았으므로 나중에 정상 금액으로 재적립 가능
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 7, ref)));
        assertEq(points.totalOf(acct), 7);
    }

    function test_batchSkipEmitsEvent() public {
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
        bytes32 key = points.refKeyOf(acct, policyAttendance, ref);
        vm.expectEmit(true, false, false, true);
        emit AwardSkipped(key, points.R_DUP_REF());
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
    }

    function test_batchSummaryEvent() public {
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));

        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](2);
        items[0] = _award(acct, walletA, seasonS1, policyAttendance, 100, ref); // skip
        items[1] = _award(acct2, walletB, seasonS1, policyMint, 40, keccak256("ok")); // award
        vm.expectEmit(false, false, false, true);
        emit BatchAwarded(1, 1, 40);
        points.awardBatch(items);
    }

    // ─── 지갑 미연결 — 기록만, 민팅 skip ────────────────────────
    function test_batchRecordsWithoutWallet() public {
        points.awardBatch(_one(_award(acct, address(0), seasonS1, policyAttendance, 100, ref)));
        assertEq(points.totalOf(acct), 100);
        assertEq(points.totalRecords(), 1);
        assertEq(token.totalSupply(), 0, "no wallet must not mint");
    }

    // ─── 이벤트 호환 (v3 인덱서/익스플로러) ─────────────────────
    function test_batchEmitsPointAwardedIdenticalToV3() public {
        vm.expectEmit(true, true, true, true);
        emit PointAwarded(acct, seasonS1, policyAttendance, 100, ref);
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
    }

    function test_batchEmitsErc20TransferFromZero() public {
        // 홀더 집계는 표준 Transfer(0x0 → wallet) 로만 잡힌다 — 반드시 유지.
        vm.expectEmit(true, true, false, true);
        emit Transfer(address(0), walletA, 100);
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
    }

    // ─── MINT_ONLY (유저 서명 tx 로 이미 앵커된 이벤트) ──────────
    function test_mintOnlySkipsRecord() public {
        points.awardBatch(
            _one(_award(acct, walletA, seasonS1, points.MINT_ONLY(), 25, keccak256("slot-key")))
        );
        assertEq(token.balanceOf(walletA), 25, "mint-only must mint");
        assertEq(points.totalOf(acct), 0, "mint-only must not accumulate");
        assertEq(points.totalRecords(), 0);
    }

    function test_mintOnlyIsIdempotent() public {
        bytes32 rid = keccak256("slot-key");
        points.awardBatch(_one(_award(acct, walletA, seasonS1, points.MINT_ONLY(), 25, rid)));
        points.awardBatch(_one(_award(acct, walletA, seasonS1, points.MINT_ONLY(), 25, rid)));
        assertEq(token.balanceOf(walletA), 25);
    }

    function test_mintOnlyWithoutWalletSkips() public {
        points.awardBatch(
            _one(_award(acct, address(0), seasonS1, points.MINT_ONLY(), 25, keccak256("slot-key")))
        );
        assertEq(token.totalSupply(), 0);
        assertEq(points.totalRecords(), 0);
    }

    function test_mixedRecordAndMintOnlyInOneBatch() public {
        HodlerPoints.Award[] memory items = new HodlerPoints.Award[](2);
        items[0] = _award(acct, walletA, seasonS1, points.MINT_ONLY(), 10, keccak256("slot"));
        items[1] = _award(acct, walletA, seasonS1, bytes32(bytes("STREAK_BONUS")), 30, keccak256("sb"));
        points.awardBatch(items);
        assertEq(token.balanceOf(walletA), 40, "both mint in one tx");
        assertEq(points.totalOf(acct), 30, "only the recorded one accumulates");
        assertEq(points.totalRecords(), 1);
    }

    // ─── 토큰 미배선 ───────────────────────────────────────────
    function test_recordsWhenTokenUnset() public {
        HodlerPoints bare = new HodlerPoints(admin, address(0));
        vm.prank(admin);
        bare.setOperator(operator, true);
        bare.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
        assertEq(bare.totalOf(acct), 100, "record must work before token wiring");
    }

    function test_setPointsTokenByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert(bytes("HPTS: not admin"));
        points.setPointsToken(address(token));
    }

    // ─── recordAndMint (단건) ──────────────────────────────────
    function test_recordAndMintSingle() public {
        points.recordAndMint(_award(acct, walletA, seasonS1, policyAttendance, 100, ref));
        assertEq(points.totalOf(acct), 100);
        assertEq(token.balanceOf(walletA), 100);
    }

    function test_recordAndMintDuplicateReverts() public {
        points.recordAndMint(_award(acct, walletA, seasonS1, policyAttendance, 100, ref));
        vm.expectRevert();
        points.recordAndMint(_award(acct, walletA, seasonS1, policyAttendance, 100, ref));
    }

    function test_recordAndMintByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert(bytes("HPTS: not operator"));
        points.recordAndMint(_award(acct, walletA, seasonS1, policyAttendance, 100, ref));
    }

    // ─── v3 회귀 — record ─────────────────────────────────────
    function test_recordAccumulates() public {
        points.record(acct, seasonS1, policyAttendance, 100, ref);
        assertEq(points.totalOf(acct), 100);
        assertEq(points.seasonTotalOf(seasonS1, acct), 100);
        assertEq(points.totalRecords(), 1);
        assertEq(points.totalPoints(), 100);

        points.record(acct, seasonS1, policyMint, 50, keccak256("swap-1"));
        assertEq(points.totalOf(acct), 150);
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

    function test_recordDuplicateRefReverts() public {
        points.record(acct, seasonS1, policyAttendance, 100, ref);
        vm.expectRevert(bytes("HPTS: dup ref"));
        points.record(acct, seasonS1, policyAttendance, 100, ref);
    }

    /// record ↔ awardBatch 는 **같은 멱등 키 공간**을 쓴다 (경로가 섞여도 이중 적립 없음).
    function test_recordAndBatchShareIdempotencyKey() public {
        points.record(acct, seasonS1, policyAttendance, 100, ref);
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
        assertEq(points.totalOf(acct), 100);
        assertEq(token.totalSupply(), 0, "skipped item must not mint");
    }

    // ─── v3 회귀 — checkIn ────────────────────────────────────
    function test_checkInSucceedsAndStoresSlot() public {
        vm.warp(1_700_002_800);
        vm.prank(walletA);
        points.checkIn(seasonS1);
        assertEq(points.lastCheckInSlot(walletA), 1_700_002_800 / 1 hours);
    }

    function test_checkInEmitsEventFields() public {
        vm.warp(1_700_002_800);
        vm.expectEmit(true, true, false, true);
        emit UserCheckIn(walletA, seasonS1, 1_700_002_800 / 1 hours);
        vm.prank(walletA);
        points.checkIn(seasonS1);
    }

    function test_checkInSameSlotReverts() public {
        vm.warp(1_700_002_800);
        vm.prank(walletA);
        points.checkIn(seasonS1);
        vm.warp(1_700_002_800 + 59 minutes);
        vm.prank(walletA);
        vm.expectRevert(bytes("already checked in"));
        points.checkIn(seasonS1);
    }

    function test_checkInNextSlotSucceeds() public {
        vm.warp(1_700_002_800);
        vm.prank(walletA);
        points.checkIn(seasonS1);
        vm.warp(1_700_002_800 + 1 hours);
        vm.prank(walletA);
        points.checkIn(noSeason);
        assertEq(points.lastCheckInSlot(walletA), (1_700_002_800 + 1 hours) / 1 hours);
    }

    function test_checkInIsolatedPerWallet() public {
        vm.warp(1_700_002_800);
        vm.prank(walletA);
        points.checkIn(seasonS1);
        vm.prank(walletB);
        points.checkIn(seasonS1);
        assertEq(points.lastCheckInSlot(walletA), points.lastCheckInSlot(walletB));
    }

    // ─── v3 회귀 — attest ─────────────────────────────────────
    function test_attestMarksKeyUsed() public {
        bytes32 action = bytes32(bytes("MISSION_JOIN"));
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(walletA);
        points.attest(action, refId);
        assertTrue(points.attestUsed(keccak256(abi.encodePacked(walletA, action, refId))));
    }

    function test_attestEmitsEventFields() public {
        bytes32 action = bytes32(bytes("SURVEY_SUBMIT"));
        bytes32 refId = keccak256("survey-cuid-1");
        vm.expectEmit(true, true, false, true);
        emit UserAttest(walletA, action, refId);
        vm.prank(walletA);
        points.attest(action, refId);
    }

    function test_attestReuseReverts() public {
        bytes32 action = bytes32(bytes("MISSION_COMPLETE"));
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(walletA);
        points.attest(action, refId);
        vm.prank(walletA);
        vm.expectRevert(bytes("already attested"));
        points.attest(action, refId);
    }

    function test_attestDifferentRefIdAllowed() public {
        bytes32 action = bytes32(bytes("SWAP_CONVERT"));
        vm.prank(walletA);
        points.attest(action, keccak256("nonce-1"));
        vm.prank(walletA);
        points.attest(action, keccak256("nonce-2"));
        assertTrue(points.attestUsed(keccak256(abi.encodePacked(walletA, action, keccak256("nonce-2")))));
    }

    function test_attestIsolatedPerWallet() public {
        bytes32 action = bytes32(bytes("MISSION_JOIN"));
        bytes32 refId = keccak256("mission-cuid-1");
        vm.prank(walletA);
        points.attest(action, refId);
        vm.prank(walletB);
        points.attest(action, refId);
    }

    // ─── v3 회귀 — roles ──────────────────────────────────────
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

    /// v4 가 토큰 operator 로 등록되지 않으면 민팅이 revert 하고 **배치 전체가 revert** 한다
    /// (배선 문제를 조용히 삼키지 않는다 — 백엔드 simulate 단계에서 즉시 표면화).
    function test_batchRevertsWhenNotTokenOperator() public {
        vm.prank(admin);
        token.setOperator(address(points), false);
        vm.expectRevert(bytes("HSP: not operator"));
        points.awardBatch(_one(_award(acct, walletA, seasonS1, policyAttendance, 100, ref)));
    }
}
