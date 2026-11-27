// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { MiniTest } from "./utils/MiniTest.sol";
import { HstToken } from "../src/HstToken.sol";
import { HstTreasury } from "../src/HstTreasury.sol";
import { HstOpGate } from "../src/HstOpGate.sol";
import { MockUSDT } from "./mocks/MockUSDT.sol";

/** 체인 수준 멱등 관문: 같은 opId 는 한 번만 반영된다. 로컬 forge 전용 (배포 없음). */
contract HstOpGateTest is MiniTest {
    MockUSDT internal usdt;
    HstToken internal hst;
    HstTreasury internal treasury;
    HstOpGate internal gate;

    address internal admin = address(0xA11CE);
    address internal operator = address(this);
    address internal stranger = address(0xBEEF);
    bytes32 internal acct = keccak256("user-1");

    function setUp() public {
        usdt = new MockUSDT();
        hst = new HstToken(admin);
        treasury = new HstTreasury(admin, address(usdt), address(hst), 6);

        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = HstTreasury.mintPurchasedToUser.selector;
        selectors[1] = HstTreasury.mintCreditToUser.selector;
        selectors[2] = HstTreasury.distributeOrMintEarned.selector;
        selectors[3] = HstTreasury.burnFromUser.selector;
        selectors[4] = HstTreasury.consumeUserHst.selector;
        selectors[5] = HstTreasury.distributeCreditFromFoundation.selector;
        // 관리자 HST 구매(예치 p0 + 담보 민팅 p1, ChainSettlement PURCHASE)도 관문을 거친다.
        selectors[6] = HstTreasury.collateralizedMint.selector;
        gate = new HstOpGate(admin, address(treasury), address(usdt), selectors);

        vm.startPrank(admin);
        hst.setOperator(address(treasury), true);
        // 전환 뒤 모습: 관문만 treasury operator. 테스트 계약(=백엔드)은 관문의 operator.
        treasury.setOperator(address(gate), true);
        gate.setOperator(operator, true);
        vm.stopPrank();

        usdt.mint(operator, 1000e6);
        usdt.approve(address(gate), type(uint256).max);
        gate.depositCollateral(keccak256("deposit-1"), 1000e6);
    }

    function _mint(uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(HstTreasury.mintPurchasedToUser.selector, keccak256("user-1"), amount, uint64(0));
    }

    function test_depositViaGate() public view {
        assertEq(treasury.totalDeposited(), 1000e18);
        assertEq(usdt.balanceOf(address(treasury)), 1000e6);
        assertTrue(gate.isDone(keccak256("deposit-1")));
    }

    function test_duplicateDepositRejected() public {
        usdt.mint(operator, 10e6);
        vm.expectRevert();
        gate.depositCollateral(keccak256("deposit-1"), 10e6);
        assertEq(treasury.totalDeposited(), 1000e18, "second deposit must not land");
    }

    function test_execOnce() public {
        bytes32 op = keccak256("CHAIN_SETTLEMENT:s1");
        gate.exec(op, _mint(5e18));
        (uint256 p,,) = hst.breakdownOf(acct);
        assertEq(p, 5e18);
        assertTrue(gate.isDone(op));
        assertTrue(gate.doneAt(op) > 0);
        assertTrue(treasury.isBalanced());
    }

    function test_duplicateOpIdRejected() public {
        bytes32 op = keccak256("CHAIN_SETTLEMENT:s2");
        gate.exec(op, _mint(5e18));
        vm.expectRevert(abi.encodeWithSelector(HstOpGate.OpAlreadyDone.selector, op, gate.doneAt(op)));
        gate.exec(op, _mint(5e18));
        (uint256 p,,) = hst.breakdownOf(acct);
        assertEq(p, 5e18, "balance changed only once");
    }

    function test_duplicateWithDifferentPayloadStillRejected() public {
        // 같은 업무 연산을 다른 calldata (다른 nonce·금액) 로 다시 보내도 opId 가 같으면 거절된다.
        bytes32 op = keccak256("CHAIN_SETTLEMENT:s3");
        gate.exec(op, _mint(5e18));
        vm.expectRevert();
        gate.exec(op, _mint(7e18));
        (uint256 p,,) = hst.breakdownOf(acct);
        assertEq(p, 5e18);
    }

    function test_debitAutoReturnsTreasuryResult() public {
        gate.exec(keccak256("m"), _mint(10e18));
        bytes memory ret = gate.exec(
            keccak256("CHAIN_SETTLEMENT:debit"),
            abi.encodeWithSelector(HstTreasury.consumeUserHst.selector, acct, 4e18)
        );
        (uint256 fromCredit, uint256 fromPurchased, uint256 fromEarned) = abi.decode(ret, (uint256, uint256, uint256));
        assertEq(fromCredit, 0);
        assertEq(fromPurchased, 4e18);
        assertEq(fromEarned, 0);
        vm.expectRevert();
        gate.exec(keccak256("CHAIN_SETTLEMENT:debit"), abi.encodeWithSelector(HstTreasury.consumeUserHst.selector, acct, 4e18));
        assertEq(hst.balanceOf(acct), 6e18, "debited once");
    }

    function test_failedInnerCallDoesNotMarkDone() public {
        bytes32 op = keccak256("CHAIN_SETTLEMENT:short");
        // 잔액 없는 소각 → 내부 revert → 기록도 되돌려진다 → 나중에 같은 opId 로 다시 시도할 수 있다.
        vm.expectRevert();
        gate.exec(op, abi.encodeWithSelector(HstTreasury.burnFromUser.selector, acct, uint8(0), 1e18));
        assertFalse(gate.isDone(op), "failed op must stay retryable");
        gate.exec(keccak256("m2"), _mint(2e18));
        gate.exec(op, abi.encodeWithSelector(HstTreasury.burnFromUser.selector, acct, uint8(0), 1e18));
        assertTrue(gate.isDone(op));
        assertEq(hst.balanceOf(acct), 1e18);
    }

    function test_batchSkipsDoneAndIsAtomic() public {
        bytes32[] memory ids = new bytes32[](2);
        bytes[] memory data = new bytes[](2);
        ids[0] = keccak256("b:p0");
        ids[1] = keccak256("b:p1");
        data[0] = _mint(1e18);
        data[1] = _mint(2e18);
        gate.exec(ids[0], data[0]);
        (uint256 executed, uint256 skipped) = gate.execBatch(ids, data);
        assertEq(executed, 1);
        assertEq(skipped, 1);
        assertEq(hst.balanceOf(acct), 3e18);

        // 두 번째 항목이 실패하면 첫 항목도 반영되지 않는다.
        bytes32[] memory ids2 = new bytes32[](2);
        bytes[] memory data2 = new bytes[](2);
        ids2[0] = keccak256("c:p0");
        ids2[1] = keccak256("c:p1");
        data2[0] = abi.encodeWithSelector(HstTreasury.burnFromUser.selector, acct, uint8(0), 1e18);
        data2[1] = abi.encodeWithSelector(HstTreasury.burnFromUser.selector, acct, uint8(0), 100e18);
        vm.expectRevert();
        gate.execBatch(ids2, data2);
        assertFalse(gate.isDone(ids2[0]));
        assertEq(hst.balanceOf(acct), 3e18, "partial burn rolled back");
    }

    /// 관리자 구매(PURCHASE): 예치(p0)와 담보 민팅(p1) 이 부분마다 한 번만 반영된다.
    function test_purchaseDepositAndCollateralizedMintOnce() public {
        bytes32 p0 = keccak256("CHAIN_SETTLEMENT:buy:p0");
        bytes32 p1 = keccak256("CHAIN_SETTLEMENT:buy:p1");
        bytes memory mintCall =
            abi.encodeWithSelector(HstTreasury.collateralizedMint.selector, acct, uint256(5e6), uint16(0), uint64(0));
        usdt.mint(operator, 5e6);
        gate.depositCollateral(p0, 5e6);
        gate.exec(p1, mintCall);
        // 결과 불명 뒤 같은 연산을 다시 보내도 (예치·민팅 모두) 체인이 거절한다.
        usdt.mint(operator, 5e6);
        vm.expectRevert();
        gate.depositCollateral(p0, 5e6);
        vm.expectRevert();
        gate.exec(p1, mintCall);
        (uint256 purchased,,) = hst.breakdownOf(acct);
        assertEq(purchased, 5e18, "minted once");
        assertEq(treasury.totalDeposited(), 1005e18, "deposited once");
        assertTrue(treasury.isBalanced());
    }

    /// 다중 버킷 소각 묶음: 같은 묶음을 다시 보내면 전부 건너뛴다 (두 번 소각되지 않는다).
    function test_batchBurnReplayIsNoop() public {
        gate.exec(keccak256("seed"), _mint(10e18));
        bytes32[] memory ids = new bytes32[](2);
        bytes[] memory data = new bytes[](2);
        ids[0] = keccak256("CHAIN_SETTLEMENT:split:p0");
        ids[1] = keccak256("CHAIN_SETTLEMENT:split:p1");
        data[0] = abi.encodeWithSelector(HstTreasury.burnFromUser.selector, acct, uint8(0), 3e18);
        data[1] = abi.encodeWithSelector(HstTreasury.burnFromUser.selector, acct, uint8(0), 2e18);
        gate.execBatch(ids, data);
        (uint256 executed, uint256 skipped) = gate.execBatch(ids, data);
        assertEq(executed, 0);
        assertEq(skipped, 2);
        assertEq(hst.balanceOf(acct), 5e18, "burned once");
    }

    function test_doneAtMany() public {
        gate.exec(keccak256("x"), _mint(1e18));
        bytes32[] memory ids = new bytes32[](2);
        ids[0] = keccak256("x");
        ids[1] = keccak256("y");
        uint256[] memory blocks = gate.doneAtMany(ids);
        assertTrue(blocks[0] > 0);
        assertEq(blocks[1], 0);
    }

    function test_zeroOpIdRejected() public {
        vm.expectRevert(HstOpGate.ZeroOpId.selector);
        gate.exec(bytes32(0), _mint(1e18));
    }

    function test_selectorAllowlist() public {
        // withdrawUsdt 등 허용 목록 밖 함수는 관문으로 부를 수 없다.
        bytes memory data = abi.encodeWithSelector(HstTreasury.mintToFoundation.selector, 1e18);
        vm.expectRevert(abi.encodeWithSelector(HstOpGate.SelectorNotAllowed.selector, HstTreasury.mintToFoundation.selector));
        gate.exec(keccak256("f"), data);
    }

    function test_onlyOperator() public {
        vm.prank(stranger);
        vm.expectRevert(HstOpGate.NotOperator.selector);
        gate.exec(keccak256("s"), _mint(1e18));
    }

    function test_directTreasuryCallBlockedAfterCutover() public {
        // operator EOA(=이 계약)는 treasury operator 가 아니다 → 관문 우회 불가.
        vm.expectRevert();
        treasury.mintPurchasedToUser(acct, 1e18, 0);
    }

    function test_adminTwoStep() public {
        vm.prank(admin);
        gate.transferAdmin(stranger);
        assertEq(gate.admin(), admin);
        vm.prank(stranger);
        gate.acceptAdmin();
        assertEq(gate.admin(), stranger);
    }
}
