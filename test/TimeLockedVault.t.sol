// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {TimeLockedVault} from "../src/TimeLockedVault.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {RejectingReceiver} from "./mocks/RejectingReceiver.sol";
import {FeeOnTransferToken} from "./mocks/FeeOnTransferToken.sol";
import {ReentrantAttacker} from "./mocks/ReentrantAttacker.sol";

contract TimeLockedVaultTest is Test {
    //// CONTRACT UNDER TEST ////
    TimeLockedVault vault;

    //// MOCKS ////
    MockERC20 token;

    //// TEST ACTORS ////
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address charlie = makeAddr("charlie");

    //// CONSTANTS ////
    uint256 constant STARTING_ETH_BALANCE = 100 ether;
    uint256 constant STARTING_TOKEN_BALANCE = 1_000_000 ether;
    uint256 constant DEPOSIT_AMOUNT = 1 ether;
    uint256 constant LOCK_DURATION = 30 days;
    uint256 constant GRACE_PERIOD = 7 days;

    function setUp() external {
        // Deploy contract under test
        vault = new TimeLockedVault();

        // Deploy mock ERC20
        token = new MockERC20("Test Token", "TST");

        // Fund test actors with ETH
        vm.deal(alice, STARTING_ETH_BALANCE);
        vm.deal(bob, STARTING_ETH_BALANCE);
        vm.deal(charlie, STARTING_ETH_BALANCE);

        // Mint tokens to test actors
        token.mint(alice, STARTING_TOKEN_BALANCE);
        token.mint(bob, STARTING_TOKEN_BALANCE);
        token.mint(charlie, STARTING_TOKEN_BALANCE);
    }

    /////////////////////////////
    /////// DEPOSIT TESTS ///////
    /////////////////////////////

    //// REVERT TESTS OF DEPOSITS ////
    function test_Deposit_RevertsIfAmountIsZero() external {
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositAmountMustBeNonZero.selector);
        vault.deposit(address(0), 0, LOCK_DURATION, address(0), GRACE_PERIOD);
    }

    function test_Deposit_RevertsIfLockDurationIsZero() external {
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__LockDurationMustBeNonZero.selector);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, 0, address(0), GRACE_PERIOD);
    }

    function test_Deposit_RevertsIfBeneficiaryIsMsgSender() external {
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositorCannotBeTheBeneficiary.selector);
        vault.deposit(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, address(alice), GRACE_PERIOD);
    }

    function test_DepositETH_RevertsIfMsgValueDoesNotMatchAmount() external {
        uint256 wrongMsgValue = 0 ether;
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__InvalidAmountSent.selector);
        vault.deposit{value: wrongMsgValue}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, address(bob), GRACE_PERIOD);
    }

    function test_DepositERC20_RevertsIfMsgValueIsNonZero() external {
        uint256 intentionalMsgValue = 1 ether;
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__InvalidAmountSent.selector);
        vault.deposit{value: intentionalMsgValue}(
            address(token), DEPOSIT_AMOUNT, LOCK_DURATION, address(bob), GRACE_PERIOD
        );
    }

    function test_DepositETH_RevertsIfMsgValueExceedsAmount() external {
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__InvalidAmountSent.selector);
        vault.deposit{value: 2 ether}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
    }

    function test_Deposit_RevertsIfLockDurationCausesOverflow() external {
        vm.prank(alice);
        vm.expectRevert();
        vault.deposit{value: 1 ether}(address(0), DEPOSIT_AMOUNT, type(uint256).max, bob, GRACE_PERIOD);
    }

    //// HAPPPY PATH TEST OF DEPOSIT ////
    function test_DepositETH_HappyPath() external {
        uint256 expectedUnlockTime = block.timestamp + LOCK_DURATION;
        uint256 expectedBeneficiaryUnlockTime = expectedUnlockTime + GRACE_PERIOD;

        uint256 aliceEthBefore = alice.balance;
        uint256 vaultEthBefore = address(vault).balance;

        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // Balances moved correctly
        assertEq(alice.balance, aliceEthBefore - DEPOSIT_AMOUNT, "Alice balance did not decrease correctly");
        assertEq(address(vault).balance, vaultEthBefore + DEPOSIT_AMOUNT, "Vault balance did not increase correctly");

        // Deposit count incremented
        assertEq(vault.getDepositCount(alice), 1, "Deposit count should be 1");

        // Struct fields are correct
        TimeLockedVault.Deposit memory d = vault.getDeposit(alice, 0);
        assertEq(d.depositor, alice, "Depositor mismatch");
        assertEq(d.token, address(0), "Token should be address(0) for ETH");
        assertEq(d.amount, DEPOSIT_AMOUNT, "Amount mismatch");
        assertEq(d.unlockTime, expectedUnlockTime, "UnlockTime mismatch");
        assertEq(d.beneficiary, bob, "Beneficiary mismatch");
        assertEq(d.beneficiaryUnlockTime, expectedBeneficiaryUnlockTime, "BeneficiaryUnlockTime mismatch");
        assertEq(d.withdrawn, false, "Withdrawn should be false");
    }

    function test_DepositERC20_HappyPathAndEmitsEvent() external {
        uint256 expectedUnlockTime = block.timestamp + LOCK_DURATION;
        uint256 expectedBeneficiaryUnlockTime = expectedUnlockTime + GRACE_PERIOD;

        uint256 aliceTokenBefore = token.balanceOf(alice);
        uint256 vaultTokenBefore = token.balanceOf(address(vault));

        vm.startPrank(alice);
        token.approve(address(vault), DEPOSIT_AMOUNT);

        // Tell Foundry to expect the next call to emit this exact event.
        // The four bool args = (check topic1, check topic2, check topic3, check data).
        // All true = strict match on all indexed + non-indexed fields.
        vm.expectEmit(true, true, false, true, address(vault));
        emit TimeLockedVault.Deposited(
            alice, // indexed: depositor
            0, // indexed: depositId
            address(token), // data: token
            DEPOSIT_AMOUNT, // data: amount
            expectedUnlockTime, // data: unlockTime
            bob, // data: beneficiary
            expectedBeneficiaryUnlockTime // data: beneficiaryUnlockTime
        );

        vault.deposit(address(token), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
        vm.stopPrank();

        // Balance assertions
        assertEq(token.balanceOf(alice), aliceTokenBefore - DEPOSIT_AMOUNT);
        assertEq(token.balanceOf(address(vault)), vaultTokenBefore + DEPOSIT_AMOUNT);

        // Struct assertions
        TimeLockedVault.Deposit memory d = vault.getDeposit(alice, 0);
        assertEq(d.depositor, alice);
        assertEq(d.token, address(token));
        assertEq(d.amount, DEPOSIT_AMOUNT);
        assertEq(d.unlockTime, expectedUnlockTime);
        assertEq(d.beneficiary, bob);
        assertEq(d.beneficiaryUnlockTime, expectedBeneficiaryUnlockTime);
        assertFalse(d.withdrawn);
    }

    function test_Deposit_WithNoBeneficiary_AllowedAndStoresAddressZero() external {
        uint256 expectedUnlockTime = block.timestamp + LOCK_DURATION;
        uint256 aliceEthBefore = alice.balance;
        uint256 vaultEthBefore = address(vault).balance;

        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, address(0), 0);

        // Balances moved correctly
        assertEq(alice.balance, aliceEthBefore - DEPOSIT_AMOUNT, "Alice balance did not decrease correctly");
        assertEq(address(vault).balance, vaultEthBefore + DEPOSIT_AMOUNT, "Vault balance did not increase correctly");

        // Deposit count incremented
        assertEq(vault.getDepositCount(alice), 1, "Deposit count should be 1");

        // Struct fields are correct
        TimeLockedVault.Deposit memory d = vault.getDeposit(alice, 0);
        assertEq(d.depositor, alice, "Depositor mismatch");
        assertEq(d.token, address(0), "Token should be address(0) for ETH");
        assertEq(d.amount, DEPOSIT_AMOUNT, "Amount mismatch");
        assertEq(d.unlockTime, expectedUnlockTime, "UnlockTime mismatch");
        assertEq(d.beneficiary, address(0), "Beneficiary mismatch");
        assertEq(d.beneficiaryUnlockTime, expectedUnlockTime + 0, "BeneficiaryUnlockTime mismatch");
        assertEq(d.withdrawn, false, "Withdrawn should be false");
    }

    function test_Deposit_WithZeroGracePeriod_BeneficiaryUnlockTimeEqualsUnlockTime() external {
        uint256 expectedUnlockTime = block.timestamp + LOCK_DURATION;
        uint256 aliceEthBefore = alice.balance;
        uint256 vaultEthBefore = address(vault).balance;
        uint256 beneficiaryGracePeriod = 0;

        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, beneficiaryGracePeriod);

        // Balances moved correctly
        assertEq(alice.balance, aliceEthBefore - DEPOSIT_AMOUNT, "Alice balance did not decrease correctly");
        assertEq(address(vault).balance, vaultEthBefore + DEPOSIT_AMOUNT, "Vault balance did not increase correctly");

        // Deposit count incremented
        assertEq(vault.getDepositCount(alice), 1, "Deposit count should be 1");

        // Struct fields are correct
        TimeLockedVault.Deposit memory d = vault.getDeposit(alice, 0);
        assertEq(d.depositor, alice, "Depositor mismatch");
        assertEq(d.token, address(0), "Token should be address(0) for ETH");
        assertEq(d.amount, DEPOSIT_AMOUNT, "Amount mismatch");
        assertEq(d.unlockTime, expectedUnlockTime, "UnlockTime mismatch");
        assertEq(d.beneficiary, bob, "Beneficiary mismatch");
        assertEq(d.beneficiaryUnlockTime, expectedUnlockTime + beneficiaryGracePeriod, "BeneficiaryUnlockTime mismatch");
        assertEq(d.withdrawn, false, "Withdrawn should be false");
    }

    //// MULTI DEPOSIT TEST ////
    function test_Deposit_SecondDepositGetsIdOne() external {
        // 1. First Deposit (Gets ID 0)
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
        assertEq(vault.getDepositCount(alice), 1, "Deposit count should be 1");

        // 2. Second Deposit (Gets ID 1)
        vm.prank(alice);
        vault.deposit{value: 10}(address(0), 10, LOCK_DURATION, bob, GRACE_PERIOD);
        assertEq(vault.getDepositCount(alice), 2, "Deposit count should be 2");

        // 3. Calculate newId based on the CURRENT state of the vault
        uint256 newId = vault.getDepositCount(alice) - 1; // 2-1, since our vault increments the count by 1

        // 4. Assert
        assertEq(newId, 1, "NewId must be 1");

        // Checking that the struct actually saved with the correct ID!
        TimeLockedVault.Deposit memory d = vault.getDeposit(alice, newId);
        assertEq(d.amount, 10, "Deposit amount mismatch on ID 1");
    }

    function test_Deposit_MultipleUsersHaveIndependentIdSpaces() external {
        // 1. Alice makes her first deposit (Should get ID 0)
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        assertEq(vault.getDepositCount(alice), 1, "Alice should have 1 deposit");
        TimeLockedVault.Deposit memory aliceFirstDeposit = vault.getDeposit(alice, 0);
        assertEq(aliceFirstDeposit.depositor, alice, "Alice should own her ID 0");

        // 2. Bob makes his first deposit (Should ALSO get ID 0)
        vm.prank(bob);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, charlie, GRACE_PERIOD);

        assertEq(vault.getDepositCount(bob), 1, "Bob should have exactly 1 deposit");
        TimeLockedVault.Deposit memory bobFirstDeposit = vault.getDeposit(bob, 0);
        assertEq(bobFirstDeposit.depositor, bob, "Bob should own his independent ID 0");

        // 3. Alice makes a second deposit (Should get ID 1)
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 4. The Cross-Contamination Assertions (The most important part)
        assertEq(vault.getDepositCount(alice), 2, "Alice's count should increase to 2");
        TimeLockedVault.Deposit memory aliceSecondDeposit = vault.getDeposit(alice, 1);
        assertEq(aliceSecondDeposit.depositor, alice, "Alice should own her ID 1");

        // Prove Bob's state was completely untouched by Alice's second deposit
        assertEq(vault.getDepositCount(bob), 1, "Bob's count must remain 1 after Alice deposits");
    }

    /////////////////////////////
    ////// WITHDRAW TESTS ///////
    /////////////////////////////

    //// Revert Tests of Withdraw ////

    function test_Withdraw_RevertsIfDepositIdOutOfRange() external {
        // 1. Alice makes her deposit
        vm.startPrank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Alice try to make her withdraw with wrong ID
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositDoesNotExist.selector);
        vault.withdraw(1);
        vm.stopPrank();
    }

    function test_Withdraw_RevertsIfAlreadyWithdrawn() external {
        // 1. Alice makes her deposit
        vm.startPrank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Alice try to make her withdraw with Id 0
        // Jump forward past the unlock time
        vm.warp(block.timestamp + LOCK_DURATION + 1);
        vault.withdraw(0);

        // 3. Alice try to make her withdraw again with Id 0
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositAlreadyWithdrawn.selector);
        vault.withdraw(0);

        vm.stopPrank();
    }

    function test_Withdraw_RevertsIfLockTimeNotPassed() external {
        // 1. Alice makes her deposit
        vm.startPrank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Alice try to make her withdraw with Id 0 with Lock Duration not passed
        vm.expectRevert(TimeLockedVault.TimeLockedVault__VaultLockTimeHasNotPassedYet.selector);
        vault.withdraw(0);

        vm.stopPrank();
    }

    function test_Withdraw_OtherUsersCannotAccessYourDeposits() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Charlie tries to withdraw directly with the Id '0'
        vm.prank(charlie);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositDoesNotExist.selector);
        vault.withdraw(0);
    }

    function test_Withdraw_RevertsIfBeneficiaryAlreadyClaimed() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // Jump forward past the unlock time
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);

        // 2. Bob is claiming as a beneficiary
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);

        // 3. Now alice tries to withdraw
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositAlreadyWithdrawn.selector);
        vault.withdraw(0);
    }

    //// Happy Tests of Withdraw ////
    function test_WithdrawETH_HappyPath() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the unlock time
        vm.warp(block.timestamp + LOCK_DURATION + 1);
        uint256 aliceEthBeforeWithdraw = alice.balance;

        // 3. Alice withdraws her deposit
        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockedVault.Withdrawn(alice, 0, alice, address(0), DEPOSIT_AMOUNT);
        vm.prank(alice);
        vault.withdraw(0);

        uint256 aliceEthAfterWithdraw = alice.balance;

        // 4. Check that the struct is updated
        TimeLockedVault.Deposit memory w = vault.getDeposit(alice, 0);
        assertEq(w.withdrawn, true, "Withdrawn should be true");
        assertEq(
            aliceEthAfterWithdraw, aliceEthBeforeWithdraw + DEPOSIT_AMOUNT, "Alice's balance is not correctly updated"
        );
    }

    function test_WithdrawERC20_HappyPath() external {
        uint256 aliceTokenBeforeDeposit = token.balanceOf(alice);
        uint256 initialVaultBalance = token.balanceOf(address(vault));

        // We first give the allowance to the vault to use our tokens and then deposit
        vm.startPrank(alice);
        token.approve(address(vault), DEPOSIT_AMOUNT);
        vault.deposit(address(token), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
        vm.stopPrank();

        uint256 vaultBalaceAfterDeposit = token.balanceOf(address(vault));
        uint256 aliceTokenAfterDeposit = token.balanceOf(alice);
        assertEq(aliceTokenAfterDeposit, aliceTokenBeforeDeposit - DEPOSIT_AMOUNT, "Deposited Amount is Wrong");
        assertEq(
            vaultBalaceAfterDeposit,
            initialVaultBalance + DEPOSIT_AMOUNT,
            "Vault balace is not updated properly after deposit"
        );

        // Jump forward past the unlock time
        vm.warp(block.timestamp + LOCK_DURATION + 1);

        uint256 aliceTokenBeforeWithdraw = token.balanceOf(alice);
        uint256 vaultBalaceBeforeWithdraw = token.balanceOf(address(vault));

        // Alice now withdraws taliceTokenBeforeWithdrawhe deposited tokens
        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockedVault.Withdrawn(alice, 0, alice, address(token), DEPOSIT_AMOUNT);
        vm.prank(alice);
        vault.withdraw(0);

        uint256 aliceTokenAfterWithdraw = token.balanceOf(alice);
        uint256 vaultBalaceAfterWithdraw = token.balanceOf(address(vault));

        assertEq(
            aliceTokenAfterWithdraw,
            aliceTokenBeforeWithdraw + DEPOSIT_AMOUNT,
            "Alice's balance is not correctly updated"
        );

        assertEq(
            vaultBalaceAfterWithdraw,
            vaultBalaceBeforeWithdraw - DEPOSIT_AMOUNT,
            "Vault balace is not updated properly after withdraw"
        );
    }

    function test_WithdrawERC20AtExactUnlockTime_HappyPath() external {
        uint256 aliceTokenBeforeDeposit = token.balanceOf(alice);

        // We first give the allowance to the vault to use our tokens and then deposit
        vm.startPrank(alice);
        token.approve(address(vault), DEPOSIT_AMOUNT);
        vault.deposit(address(token), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
        vm.stopPrank();

        uint256 aliceTokenAfterDeposit = token.balanceOf(alice);
        assertEq(aliceTokenAfterDeposit, aliceTokenBeforeDeposit - DEPOSIT_AMOUNT, "Deposited Amount is Wrong");

        // Jump forward past the unlock time, exactlly
        vm.warp(block.timestamp + LOCK_DURATION); // the time check is shared between ETH and ERC20 paths

        uint256 aliceTokenBeforeWithdraw = token.balanceOf(alice);
        // Alice now withdraws taliceTokenBeforeWithdrawhe deposited tokens
        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockedVault.Withdrawn(alice, 0, alice, address(token), DEPOSIT_AMOUNT);
        vm.prank(alice);
        vault.withdraw(0);

        uint256 aliceTokenAfterWithdraw = token.balanceOf(alice);

        assertEq(
            aliceTokenAfterWithdraw,
            aliceTokenBeforeWithdraw + DEPOSIT_AMOUNT,
            "Alice's balance is not correctly updated"
        );
    }

    /////////////////////////////////////////
    ////// CLAIM AS BENEFICIARY TESTS ///////
    /////////////////////////////////////////

    //// Revert paths while claiming as beneficiary ////

    function test_ClaimAsBeneficiary_RevertsIfDepositIdOutOfRange() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the beneficiary grace time
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);

        // 3. Claim as bob with a wrong Id
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositDoesNotExist.selector);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 1);
    }

    function test_ClaimAsBeneficiary_RevertsIfAlreadyWithdrawn() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the beneficiary grace time
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);

        // 3. Claim as bob
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);

        // 4. Claim as bob again.
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositAlreadyWithdrawn.selector);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);
    }

    function test_ClaimAsBeneficiary_RevertsIfBeneficiaryNotSet() external {
        // 1. Alice makes her deposit without a beneficiary
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, address(0), 0);

        // 2. Jump forward past the Lock Duration
        vm.warp(block.timestamp + LOCK_DURATION + 1);

        // 3. Claim as bob
        vm.expectRevert(TimeLockedVault.TimeLockedVault__BeneficiaryDoesNotExistForThisDeposit.selector);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);
    }

    function test_ClaimAsBeneficiary_RevertsIfCallerIsNotAssignedBeneficiary() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the Lock Duration
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);

        // 3. Claim as charlie
        vm.expectRevert(TimeLockedVault.TimeLockedVault__NotAnAssignedBeneficiary.selector);
        vm.prank(charlie);
        vault.claimAsBeneficiary(alice, 0);
    }

    function test_ClaimAsBeneficiary_RevertsIfBeneficiaryUnlockTimeNotPassed() external {
        // 1. Alice makes her deposit with bob as her beneficiary
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 3. Claim as bob but the time has not passed
        vm.expectRevert(TimeLockedVault.TimeLockedVault__BeneficiaryUnLockTimeHasNotPassedYet.selector);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);
    }

    function test_ClaimAsBeneficiary_RevertsIfDepositorAlreadyWithdrew() external {
        // 1. Alice makes her deposit with bob as her beneficiary
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the Lock Duration
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);

        // 3. Depositor is claiming
        vm.prank(alice);
        vault.withdraw(0);

        // 4. Try to claim as bob
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositAlreadyWithdrawn.selector);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);
    }

    function test_ClaimAsBeneficiary_RevertsIfDepositorTriesToClaimAsBeneficiary() external {
        // 1. Alice makes her deposit with bob as her beneficiary
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the Lock Duration
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);

        // 3. Try to claim as alice
        vm.expectRevert(TimeLockedVault.TimeLockedVault__NotAnAssignedBeneficiary.selector);
        vm.prank(alice);
        vault.claimAsBeneficiary(alice, 0);
    }

    //// Happy paths while claiming as beneficiary ////

    function test_ClaimAsBeneficiaryETH_HappyPath() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward past the unlock time
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);
        uint256 bobEthBeforeWithdraw = bob.balance;
        uint256 vaultEthBeforeWithdraw = address(vault).balance;

        // 3. Bob withdraws his deposit
        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockedVault.Withdrawn(alice, 0, bob, address(0), DEPOSIT_AMOUNT);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);

        uint256 bobEthAfterWithdraw = bob.balance;

        // 4. Check that the struct is updated
        TimeLockedVault.Deposit memory w = vault.getDeposit(alice, 0);
        assertEq(w.withdrawn, true, "Withdrawn should be true");
        assertEq(bobEthAfterWithdraw, bobEthBeforeWithdraw + DEPOSIT_AMOUNT, "Bob's balance is not correctly updated");
        assertEq(address(vault).balance, vaultEthBeforeWithdraw - DEPOSIT_AMOUNT, "Vault balance should decrease");
    }

    function test_ClaimAsBeneficiaryERC20_HappyPath() external {
        // We first give the allowance to the vault to use our tokens and then deposit
        vm.startPrank(alice);
        token.approve(address(vault), DEPOSIT_AMOUNT);
        vault.deposit(address(token), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
        vm.stopPrank();

        // Jump forward past the unlock time
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD + 1);
        uint256 bobTokenBeforeWithdraw = token.balanceOf(bob);
        uint256 vaultTokenBeforeWithdraw = token.balanceOf(address(vault));

        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockedVault.Withdrawn(alice, 0, bob, address(token), DEPOSIT_AMOUNT);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);

        uint256 bobTokenAfterWithdraw = token.balanceOf(bob);

        assertEq(
            bobTokenAfterWithdraw, bobTokenBeforeWithdraw + DEPOSIT_AMOUNT, "Bob's balance is not correctly updated"
        );
        assertEq(
            token.balanceOf(address(vault)),
            vaultTokenBeforeWithdraw - DEPOSIT_AMOUNT,
            "Vault token balance should decrease"
        );
    }

    function test_ClaimAsBeneficiary_AllowedAtExactBeneficiaryUnlockTime() external {
        // 1. Alice makes her deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // 2. Jump forward to the exact unlock time for the beneficiary
        vm.warp(block.timestamp + LOCK_DURATION + GRACE_PERIOD);
        uint256 bobEthBeforeWithdraw = bob.balance;

        // 3. Bob withdraws his deposit
        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockedVault.Withdrawn(alice, 0, bob, address(0), DEPOSIT_AMOUNT);
        vm.prank(bob);
        vault.claimAsBeneficiary(alice, 0);

        uint256 bobEthAfterWithdraw = bob.balance;

        // 4. Check that the struct is updated
        TimeLockedVault.Deposit memory w = vault.getDeposit(alice, 0);
        assertEq(w.withdrawn, true, "Withdrawn should be true");
        assertEq(bobEthAfterWithdraw, bobEthBeforeWithdraw + DEPOSIT_AMOUNT, "Bob's balance is not correctly updated");
    }

    /////////////////////////////////////////
    ///////// OTHER CRITICAL TESTS //////////
    /////////////////////////////////////////

    function test_Withdraw_RevertsIfRecipientRejectsETH() external {
        // Deploy a contract whose receive() always reverts
        RejectingReceiver rejecter = new RejectingReceiver(address(vault));
        vm.deal(address(rejecter), STARTING_ETH_BALANCE);

        // Have the rejecter make a deposit so it becomes the depositor of record
        rejecter.depositToVault(DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // Verify the deposit landed under the rejecter's address
        assertEq(vault.getDepositCount(address(rejecter)), 1, "Rejecter should have one deposit");

        // Fast forward past the unlock
        vm.warp(block.timestamp + LOCK_DURATION + 1);

        // The rejecter calls withdraw. The vault tries to send ETH back to the rejecter.
        // The rejecter's receive() reverts, the .call returns false, and the vault
        // reverts with ETHTransferFailed.
        vm.expectRevert(TimeLockedVault.TimeLockedVault__ETHTransferFailed.selector);
        rejecter.withdrawFromVault(0);
    }

    function test_DepositERC20_RevertsIfFeeOnTransferDetected() external {
        // Deploy a fee-on-transfer token
        FeeOnTransferToken fotToken = new FeeOnTransferToken("FoT Token", "FOT");
        fotToken.mint(alice, STARTING_TOKEN_BALANCE);

        // Alice approves and tries to deposit
        vm.startPrank(alice);
        fotToken.approve(address(vault), DEPOSIT_AMOUNT);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__FeeOnTransferNotSupported.selector);
        vault.deposit(address(fotToken), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);
        vm.stopPrank();
    }

    function test_Withdraw_BlocksReentrantCall() external {
        // Deploy the attacker
        ReentrantAttacker attacker = new ReentrantAttacker(address(vault));

        // Mint tokens to the attacker (so it has something to deposit)
        attacker.mint(address(attacker), DEPOSIT_AMOUNT);

        // Initiate: attacker deposits into the vault
        attacker.startAttack(DEPOSIT_AMOUNT, LOCK_DURATION, GRACE_PERIOD);

        // Fast forward past the lock
        vm.warp(block.timestamp + LOCK_DURATION + 1);

        // Try to withdraw via the attacker. The vault will call attacker.transfer,
        // which will try to call vault.withdraw again. nonReentrant should block
        // the second call, causing the whole transaction to revert.
        vm.expectRevert(); // ReentrancyGuard's revert is generic, no specific selector
        attacker.triggerWithdraw(0);

        // After the reverted attack, the deposit should still be claimable
        // (withdrawn flag should still be false). Verify the state is intact.
        TimeLockedVault.Deposit memory d = vault.getDeposit(address(attacker), 0);
        assertFalse(d.withdrawn, "Deposit should still be claimable after failed attack");

        // The vault should still hold the tokens
        assertEq(attacker.balanceOf(address(vault)), DEPOSIT_AMOUNT, "Vault should still hold the tokens");
    }

    //////////////////////////////////////////
    ////////// VIEW FUNCTION TESTS ///////////
    //////////////////////////////////////////
    function test_GetDepositCount_ReturnsZeroForNewUser() external view {
        uint256 depositCountOfNewUser = vault.getDepositCount(alice);
        assertEq(depositCountOfNewUser, 0, "Count must be zero for new user");
    }

    function test_GetDeposit_RevertsForOutOfRangeId() external {
        // ALice makes her first deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // We check the second deposit of Alice, which does not exist
        vm.expectRevert(TimeLockedVault.TimeLockedVault__DepositDoesNotExist.selector);
        vault.getDeposit(alice, 1);
    }

    function test_GetAllDeposits_ReturnsEmptyArrayForNewUser() external view {
        // Call the view function
        TimeLockedVault.Deposit[] memory deposits = vault.getAllDeposits(address(0));

        // Assert the array is empty
        assertEq(deposits.length, 0, "New user should have zero deposits");
    }

    function test_GetAllDeposits_ReturnsAllDepositsInOrder() external {
        // 1. Alice makes her first deposit (Index 0)
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, LOCK_DURATION, bob, GRACE_PERIOD);

        // Setup custom variables for the second deposit to ensure they are distinct
        uint256 secondAmount = DEPOSIT_AMOUNT * 2;
        uint256 secondLockDuration = LOCK_DURATION * 2;
        uint256 secondGracePeriod = GRACE_PERIOD * 2;

        // 2. Alice makes her second deposit (Index 1)
        vm.prank(alice);
        vault.deposit{value: secondAmount}(address(0), secondAmount, secondLockDuration, charlie, secondGracePeriod);

        // 3. Call the view function
        TimeLockedVault.Deposit[] memory deposits = vault.getAllDeposits(alice);

        // 4. Base Assertion: Check the array length
        assertEq(deposits.length, 2, "Alice should have exactly 2 deposits");

        // 5. Correct Syntax: Load the structs from the array into memory
        TimeLockedVault.Deposit memory firstDeposit = deposits[0];
        TimeLockedVault.Deposit memory secondDeposit = deposits[1];

        // 6. Assert Order: Verify Index 0 matches the FIRST deposit
        assertEq(firstDeposit.amount, DEPOSIT_AMOUNT, "Index 0 amount mismatch");
        assertEq(firstDeposit.beneficiary, bob, "Index 0 beneficiary mismatch");

        // 7. Assert Order: Verify Index 1 matches the SECOND deposit
        assertEq(secondDeposit.amount, secondAmount, "Index 1 amount mismatch");
        assertEq(secondDeposit.beneficiary, charlie, "Index 1 beneficiary mismatch");
    }

    /////////////////////////////////////
    //////////// FUZZ TESTS /////////////
    /////////////////////////////////////

    function testFuzz_DepositETH_Withdraw_RoundTripPreservesAmount(uint96 amount, uint96 lockDuration) public {
        // Bound inputs to valid ranges
        vm.assume(amount > 0);
        vm.assume(lockDuration > 0);
        vm.assume(lockDuration < 100 * 365 days); // realistic upper bound, also avoids overflow

        // Fund alice with enough ETH for any fuzzed amount
        vm.deal(alice, uint256(amount));

        uint256 aliceEthBefore = alice.balance;

        // Deposit
        vm.prank(alice);
        vault.deposit{value: amount}(address(0), amount, lockDuration, address(0), 0);

        // Mid-flight: vault should hold the exact amount, alice should be drained
        assertEq(alice.balance, aliceEthBefore - amount, "Alice ETH mid-flight");
        assertEq(address(vault).balance, amount, "Vault ETH mid-flight");

        // Fast-forward past unlock
        vm.warp(block.timestamp + lockDuration + 1);

        // Withdraw
        vm.prank(alice);
        vault.withdraw(0);

        // Round-trip complete: alice should be exactly back where she started
        assertEq(alice.balance, aliceEthBefore, "Alice should be net-zero after round trip");
        assertEq(address(vault).balance, 0, "Vault should be empty after withdraw");
    }

    function testFuzz_Withdraw_RevertsBeforeUnlockTime(uint96 lockDuration, uint96 elapsedTime) public {
        vm.assume(lockDuration > 0);
        vm.assume(lockDuration < 100 * 365 days);
        vm.assume(elapsedTime < lockDuration); // we want elapsed < lock, i.e., not yet unlocked

        // Deposit
        vm.prank(alice);
        vault.deposit{value: DEPOSIT_AMOUNT}(address(0), DEPOSIT_AMOUNT, lockDuration, bob, GRACE_PERIOD);

        // Warp partway through, but not past the unlock
        vm.warp(block.timestamp + elapsedTime);

        // Withdraw should still revert because lock hasn't expired
        vm.prank(alice);
        vm.expectRevert(TimeLockedVault.TimeLockedVault__VaultLockTimeHasNotPassedYet.selector);
        vault.withdraw(0);
    }
}
