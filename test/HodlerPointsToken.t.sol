// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { MiniTest } from "./utils/MiniTest.sol";
import { HodlerPointsToken } from "../src/HodlerPointsToken.sol";

contract HodlerPointsTokenTest is MiniTest {
    // 테스트 대상 이벤트 재선언 — vm.expectEmit 비교용 (forge 표준 패턴).
    event Transfer(address indexed from, address indexed to, uint256 value);

    HodlerPointsToken internal hsp;
    address internal admin = address(0xA11CE);
    address internal operator = address(this);
    address internal stranger = address(0xBEEF);
    address internal alice = address(0xCAFE);
    address internal bob = address(0xD00D);

    /// require(_, "msg") 의 전체 revert payload — MiniTest 의 expectRevert(bytes) 용.
    function _err(string memory m) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", m);
    }

    function setUp() public {
        hsp = new HodlerPointsToken(admin);
        vm.prank(admin);
        hsp.setOperator(operator, true);
    }

    // ── metadata ──
    function test_decimalsIsZero() public view {
        // 포인트는 정수 — 지갑에 100 HSP 로 그대로 표시되어야 한다.
        assertEq(uint256(hsp.decimals()), 0);
    }

    function test_nameAndSymbol() public view {
        assertTrue(
            keccak256(bytes(hsp.name())) == keccak256(bytes("HodlerStation Points")),
            "name mismatch"
        );
        assertTrue(keccak256(bytes(hsp.symbol())) == keccak256(bytes("HSP")), "symbol mismatch");
    }

    // ── mint ──
    function test_mintCreditsBalanceAndSupply() public {
        hsp.mint(alice, 100);
        assertEq(hsp.balanceOf(alice), 100);
        assertEq(hsp.totalSupply(), 100);
        assertEq(hsp.totalMinted(), 100);
        assertEq(hsp.holderCount(), 1);

        hsp.mint(alice, 45);
        assertEq(hsp.balanceOf(alice), 145);
        assertEq(hsp.totalSupply(), 145);
        assertEq(hsp.totalMinted(), 145);
        // 같은 지갑 재민팅은 홀더 수를 늘리지 않는다.
        assertEq(hsp.holderCount(), 1);
    }

    function test_mintEmitsStandardTransferFromZero() public {
        // 익스플로러가 홀더로 집계하려면 Transfer(0x0, to, amount) 가 필수.
        vm.expectEmit(true, true, false, true);
        emit Transfer(address(0), alice, 100);
        hsp.mint(alice, 100);
    }

    function test_mintIsolatesAccounts() public {
        hsp.mint(alice, 100);
        hsp.mint(bob, 30);
        assertEq(hsp.balanceOf(alice), 100);
        assertEq(hsp.balanceOf(bob), 30);
        assertEq(hsp.totalSupply(), 130);
        assertEq(hsp.holderCount(), 2);
    }

    function test_mintByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert(_err("HSP: not operator"));
        hsp.mint(alice, 100);
    }

    function test_mintZeroAmountReverts() public {
        vm.expectRevert(_err("HSP: zero amount"));
        hsp.mint(alice, 0);
    }

    function test_mintToZeroAddressReverts() public {
        vm.expectRevert(_err("HSP: zero to"));
        hsp.mint(address(0), 100);
    }

    // ── burn (운영 교정) ──
    function test_burnReducesBalanceAndSupply() public {
        hsp.mint(alice, 100);
        hsp.burn(alice, 40);
        assertEq(hsp.balanceOf(alice), 60);
        assertEq(hsp.totalSupply(), 60);
        // 누적 민팅량은 burn 으로 줄지 않는다.
        assertEq(hsp.totalMinted(), 100);
    }

    function test_burnEmitsTransferToZero() public {
        hsp.mint(alice, 100);
        vm.expectEmit(true, true, false, true);
        emit Transfer(alice, address(0), 40);
        hsp.burn(alice, 40);
    }

    function test_burnOverBalanceReverts() public {
        hsp.mint(alice, 10);
        vm.expectRevert(_err("HSP: insufficient balance"));
        hsp.burn(alice, 11);
    }

    function test_burnByStrangerReverts() public {
        hsp.mint(alice, 100);
        vm.prank(stranger);
        vm.expectRevert(_err("HSP: not operator"));
        hsp.burn(alice, 1);
    }

    // ── soulbound (전송 표면 봉인) ──
    function test_transferReverts() public {
        hsp.mint(alice, 100);
        vm.prank(alice);
        vm.expectRevert(_err("soulbound"));
        hsp.transfer(bob, 1);
    }

    function test_transferFromReverts() public {
        hsp.mint(alice, 100);
        vm.prank(bob);
        vm.expectRevert(_err("soulbound"));
        hsp.transferFrom(alice, bob, 1);
    }

    function test_approveReverts() public {
        hsp.mint(alice, 100);
        vm.prank(alice);
        vm.expectRevert(_err("soulbound"));
        hsp.approve(bob, 1);
    }

    function test_allowanceIsAlwaysZero() public {
        // 조회는 revert 하지 않아야 한다 (지갑 UI 호환) — 값은 항상 0.
        hsp.mint(alice, 100);
        assertEq(hsp.allowance(alice, bob), 0);
    }

    function test_transferCannotDrainAfterMint() public {
        // 부계정 몰아주기 차단 — 실패 후에도 잔액은 그대로.
        hsp.mint(alice, 100);
        vm.prank(alice);
        vm.expectRevert(_err("soulbound"));
        hsp.transfer(bob, 100);
        assertEq(hsp.balanceOf(alice), 100);
        assertEq(hsp.balanceOf(bob), 0);
    }

    // ── roles ──
    function test_adminIsOperatorByDefault() public {
        vm.prank(admin);
        hsp.mint(alice, 5);
        assertEq(hsp.balanceOf(alice), 5);
    }

    function test_disabledOperatorReverts() public {
        vm.prank(admin);
        hsp.setOperator(operator, false);
        vm.expectRevert(_err("HSP: not operator"));
        hsp.mint(alice, 1);
    }

    function test_setOperatorByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert(_err("HSP: not admin"));
        hsp.setOperator(stranger, true);
    }

    function test_transferAdmin() public {
        vm.prank(admin);
        hsp.transferAdmin(stranger);
        assertEq(hsp.admin(), stranger);
        vm.prank(stranger);
        hsp.setOperator(stranger, true);
        vm.prank(stranger);
        hsp.mint(alice, 5);
        assertEq(hsp.balanceOf(alice), 5);
    }
}
