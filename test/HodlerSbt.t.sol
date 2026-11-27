// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import { MiniTest } from "./utils/MiniTest.sol";
import { HodlerSbt } from "../src/HodlerSbt.sol";

contract HodlerSbtTest is MiniTest {
    HodlerSbt internal sbt;
    address internal admin = address(0xA11CE);
    address internal operator = address(this);
    address internal stranger = address(0xBEEF);
    address internal holder = address(0xCAFE);
    bytes32 internal achv = keccak256("achievement-uuid-1");
    bytes32 internal achv2 = keccak256("achievement-uuid-2");

    function setUp() public {
        sbt = new HodlerSbt(admin, "https://app.hodlerstation.xyz/api/sbt/");
        vm.prank(admin);
        sbt.setOperator(operator, true);
    }

    // ── mint ──
    function test_mintAssignsOwnershipAndLock() public {
        uint256 id = sbt.mint(holder, achv);
        assertEq(id, 1);
        assertEq(sbt.ownerOf(id), holder);
        assertEq(sbt.balanceOf(holder), 1);
        assertEq(sbt.totalSupply(), 1);
        assertEq(uint256(sbt.achievementOf(id)), uint256(achv));
        assertEq(sbt.tokenOf(holder, achv), id);
        assertTrue(sbt.locked(id));
    }

    function test_mintDuplicateReverts() public {
        sbt.mint(holder, achv);
        vm.expectRevert();
        sbt.mint(holder, achv);
    }

    function test_mintDifferentAchievementsOk() public {
        sbt.mint(holder, achv);
        uint256 id2 = sbt.mint(holder, achv2);
        assertEq(id2, 2);
        assertEq(sbt.balanceOf(holder), 2);
    }

    function test_mintByStrangerReverts() public {
        vm.prank(stranger);
        vm.expectRevert();
        sbt.mint(holder, achv);
    }

    // ── burn (revoke) ──
    function test_burnClearsStateAndAllowsRegrant() public {
        uint256 id = sbt.mint(holder, achv);
        sbt.burn(id);
        assertEq(sbt.balanceOf(holder), 0);
        assertEq(sbt.totalSupply(), 0);
        assertEq(sbt.tokenOf(holder, achv), 0);
        vm.expectRevert();
        sbt.ownerOf(id);
        // 재발행 가능
        uint256 id2 = sbt.mint(holder, achv);
        assertEq(id2, 2);
    }

    function test_burnNonexistentReverts() public {
        vm.expectRevert();
        sbt.burn(999);
    }

    // ── soulbound ──
    function test_transferReverts() public {
        uint256 id = sbt.mint(holder, achv);
        vm.expectRevert();
        sbt.transferFrom(holder, stranger, id);
        vm.expectRevert();
        sbt.safeTransferFrom(holder, stranger, id);
        vm.expectRevert();
        sbt.approve(stranger, id);
        vm.expectRevert();
        sbt.setApprovalForAll(stranger, true);
    }

    // ── views ──
    function test_tokenUri() public {
        uint256 id = sbt.mint(holder, achv);
        assertEq(
            uint256(keccak256(bytes(sbt.tokenURI(id)))),
            uint256(keccak256(bytes("https://app.hodlerstation.xyz/api/sbt/1")))
        );
    }

    function test_supportsInterface() public view {
        assertTrue(sbt.supportsInterface(0x01ffc9a7)); // ERC-165
        assertTrue(sbt.supportsInterface(0x80ac58cd)); // ERC-721
        assertTrue(sbt.supportsInterface(0x5b5e139f)); // ERC-721 Metadata
        assertTrue(sbt.supportsInterface(0xb45a3c0e)); // ERC-5192
        assertTrue(!sbt.supportsInterface(0xffffffff));
    }

    // ── admin ──
    function test_setBaseURIOnlyAdmin() public {
        vm.expectRevert();
        sbt.setBaseURI("x");
        vm.prank(admin);
        sbt.setBaseURI("ipfs://x/");
        uint256 id = sbt.mint(holder, achv);
        assertEq(
            uint256(keccak256(bytes(sbt.tokenURI(id)))),
            uint256(keccak256(bytes("ipfs://x/1")))
        );
    }
}
