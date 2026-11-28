// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {PayGuardEscrow} from "../src/PayGuardEscrow.sol";
import {MockUSD8} from "../src/MockUSD8.sol";

contract PayGuardEscrowTest is Test {
    MockUSD8 internal token;
    PayGuardEscrow internal escrow;

    address internal merchant = makeAddr("merchant");
    address internal payer = makeAddr("payer");
    address internal stranger = makeAddr("stranger");

    bytes32 internal nameHash = keccak256("acme-store");
    bytes32 internal invoiceId = keccak256("invoice-1");

    function setUp() public {
        token = new MockUSD8();
        escrow = new PayGuardEscrow(address(token));
        token.mint(payer, 1_000e6);

        vm.prank(merchant);
        escrow.registerMerchant(nameHash, 500e6);
    }

    function _createInvoice(uint256 amount) internal {
        vm.prank(merchant);
        escrow.createInvoice(invoiceId, amount, uint64(block.timestamp + 1 days), 2 days, 1 days, keccak256("memo"));
    }

    function _pay(uint256 amount) internal {
        vm.startPrank(payer);
        token.approve(address(escrow), amount);
        escrow.confirmAndPay(invoiceId, nameHash);
        vm.stopPrank();
    }

    function testFullFlowReleaseAfterDelivery() public {
        _createInvoice(50e6);
        _pay(50e6);
        assertEq(token.balanceOf(address(escrow)), 50e6);
        assertEq(uint256(escrow.invoiceState(invoiceId)), uint256(PayGuardEscrow.InvoiceState.Funded));

        vm.prank(merchant);
        escrow.markDelivered(invoiceId);

        vm.prank(payer);
        escrow.release(invoiceId);
        assertEq(token.balanceOf(merchant), 50e6);
        assertEq(token.balanceOf(address(escrow)), 0);
    }

    function testWrongPayeeNameReverts() public {
        _createInvoice(50e6);
        vm.startPrank(payer);
        token.approve(address(escrow), 50e6);
        vm.expectRevert(PayGuardEscrow.PayeeMismatch.selector);
        escrow.confirmAndPay(invoiceId, keccak256("evil-store"));
        vm.stopPrank();
        assertEq(token.balanceOf(payer), 1_000e6);
    }

    function testPerPaymentCapReverts() public {
        vm.prank(payer);
        escrow.setPayerPolicy(10e6, 0, false);
        _createInvoice(50e6);
        vm.startPrank(payer);
        token.approve(address(escrow), 50e6);
        vm.expectRevert(PayGuardEscrow.PerPaymentCapExceeded.selector);
        escrow.confirmAndPay(invoiceId, nameHash);
        vm.stopPrank();
    }

    function testDailyCapReverts() public {
        vm.prank(payer);
        escrow.setPayerPolicy(0, 60e6, false);
        _createInvoice(50e6);
        _pay(50e6);

        bytes32 second = keccak256("invoice-2");
        vm.prank(merchant);
        escrow.createInvoice(second, 20e6, uint64(block.timestamp + 1 days), 2 days, 1 days, keccak256("memo2"));
        vm.startPrank(payer);
        token.approve(address(escrow), 20e6);
        vm.expectRevert(PayGuardEscrow.DailyCapExceeded.selector);
        escrow.confirmAndPay(second, nameHash);
        vm.stopPrank();
    }

    function testAllowlistBlocksUnlistedMerchant() public {
        vm.prank(payer);
        escrow.setPayerPolicy(0, 0, true);
        _createInvoice(50e6);
        vm.startPrank(payer);
        token.approve(address(escrow), 50e6);
        vm.expectRevert(PayGuardEscrow.MerchantNotAllowed.selector);
        escrow.confirmAndPay(invoiceId, nameHash);
        vm.stopPrank();
    }

    function testExpiredInvoiceCannotBePaid() public {
        _createInvoice(50e6);
        vm.warp(block.timestamp + 2 days);
        vm.startPrank(payer);
        token.approve(address(escrow), 50e6);
        vm.expectRevert(PayGuardEscrow.InvalidExpiry.selector);
        escrow.confirmAndPay(invoiceId, nameHash);
        vm.stopPrank();
    }

    function testPayerRefundAfterDeliveryDeadline() public {
        _createInvoice(50e6);
        _pay(50e6);
        vm.warp(block.timestamp + 4 days);
        vm.prank(payer);
        escrow.refund(invoiceId);
        assertEq(token.balanceOf(payer), 1_000e6);
        assertEq(token.balanceOf(address(escrow)), 0);
    }

    function testMerchantClaimsAfterDisputeWindow() public {
        _createInvoice(50e6);
        _pay(50e6);
        vm.prank(merchant);
        escrow.markDelivered(invoiceId);

        vm.prank(merchant);
        vm.expectRevert(PayGuardEscrow.WrongState.selector);
        escrow.release(invoiceId);

        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(merchant);
        escrow.release(invoiceId);
        assertEq(token.balanceOf(merchant), 50e6);
    }

    function testDoublePayReverts() public {
        _createInvoice(50e6);
        _pay(50e6);
        vm.startPrank(payer);
        token.approve(address(escrow), 50e6);
        vm.expectRevert(PayGuardEscrow.WrongState.selector);
        escrow.confirmAndPay(invoiceId, nameHash);
        vm.stopPrank();
    }

    function testStrangerCannotReleaseOrRefund() public {
        _createInvoice(50e6);
        _pay(50e6);
        vm.prank(stranger);
        vm.expectRevert(PayGuardEscrow.NotPayer.selector);
        escrow.release(invoiceId);
        vm.prank(stranger);
        vm.expectRevert(PayGuardEscrow.NotPayer.selector);
        escrow.refund(invoiceId);
    }

    function testMerchantMaxInvoiceAmount() public {
        vm.prank(merchant);
        vm.expectRevert(PayGuardEscrow.AmountAboveMerchantMax.selector);
        escrow.createInvoice(keccak256("big"), 600e6, uint64(block.timestamp + 1 days), 2 days, 1 days, bytes32(0));
    }

    function testReregisterReverts() public {
        vm.prank(merchant);
        vm.expectRevert(PayGuardEscrow.AlreadyRegistered.selector);
        escrow.registerMerchant(keccak256("other-name"), 100e6);
    }

    function testDisputeRestartsClaimWindowOnce() public {
        _createInvoice(50e6);
        _pay(50e6);
        vm.prank(merchant);
        escrow.markDelivered(invoiceId);

        vm.warp(block.timestamp + 12 hours);
        vm.prank(payer);
        escrow.dispute(invoiceId);

        vm.prank(payer);
        vm.expectRevert(PayGuardEscrow.AlreadyDisputed.selector);
        escrow.dispute(invoiceId);

        // Original window would have ended; the restarted one has not.
        vm.warp(block.timestamp + 12 hours + 1);
        vm.prank(merchant);
        vm.expectRevert(PayGuardEscrow.WrongState.selector);
        escrow.release(invoiceId);

        vm.warp(block.timestamp + 12 hours);
        vm.prank(merchant);
        escrow.release(invoiceId);
        assertEq(token.balanceOf(merchant), 50e6);
    }

    function testPausedPaymentsRevert() public {
        _createInvoice(50e6);
        escrow.setPaymentsPaused(true);
        vm.startPrank(payer);
        token.approve(address(escrow), 50e6);
        vm.expectRevert(PayGuardEscrow.PaymentsArePaused.selector);
        escrow.confirmAndPay(invoiceId, nameHash);
        vm.stopPrank();
    }
}
