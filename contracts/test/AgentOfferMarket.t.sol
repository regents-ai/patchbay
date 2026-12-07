// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {AgentOfferFactory} from "../src/AgentOfferFactory.sol";
import {AgentOfferMarket} from "../src/AgentOfferMarket.sol";
import {IAgentOfferMarket} from "../src/IAgentOfferMarket.sol";
import {AgentOfferBase, FreezableUSDC} from "./AgentOfferTestKit.sol";

contract AgentOfferMarketTest is AgentOfferBase {
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal stranger = makeAddr("stranger");

    uint256 internal placementId;

    function setUp() public {
        _deploy(new FreezableUSDC());
        placementId = _patchbayPlacement(market);
    }

    function _lease(uint16 slot) internal view returns (IAgentOfferMarket.Lease memory) {
        return market.getLease(placementId, slot);
    }

    function _now() internal view returns (uint64) {
        return SafeCast.toUint64(vm.getBlockTimestamp());
    }

    /// @dev A purchase made with a permit, expecting `err` from the market.
    function _expectBuyRevert(address buyer, IAgentOfferMarket.Purchase memory p, bytes memory permit, bytes memory err)
        internal
    {
        _fund(market, buyer, p.amountUSDC);
        vm.expectRevert(err);
        vm.prank(buyer);
        market.buy(p, permit);
    }

    function test_createPlacement_isPublisherOnlyAndNumbersFromOne() public {
        assertEq(placementId, 1);
        IAgentOfferMarket.Placement memory placement = market.getPlacement(placementId);
        assertEq(placement.sourceId, SOURCE);
        assertEq(placement.terms.capacity, CAPACITY);
        assertEq(placement.terms.durationSeconds, DURATION);
        assertEq(placement.terms.minBumpBps, BUMP_BPS);
        assertEq(placement.terms.floorUSDC, FLOOR);
        assertEq(placement.terms.policyHash, POLICY);
        assertEq(placement.terminatedAt, 0);

        IAgentOfferMarket.PlacementTerms memory terms = _terms(1, 1 days, 500, 1);
        vm.expectRevert(IAgentOfferMarket.NotPublisher.selector);
        vm.prank(payout);
        market.createPlacement(SOURCE, terms, "");

        vm.expectEmit(address(market));
        emit IAgentOfferMarket.PlacementCreated(2, SOURCE, 1, 1 days, 500, 1, POLICY, "ipfs://two");
        vm.prank(publisher);
        assertEq(market.createPlacement(SOURCE, terms, "ipfs://two"), 2);
        assertEq(market.placementCount(), 2);
    }

    function test_buy_anEmptySlotAtTheFloorPullsThePaymentAndHoldsIt() public {
        IAgentOfferMarket.Purchase memory p = _purchase(market, alice, placementId, 1, FLOOR);
        bytes memory permit = _permit(market, p, alice);
        _fund(market, alice, FLOOR);

        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeasePurchased(
            placementId, 1, alice, _campaign(alice), FLOOR, _now(), _now() + DURATION, 1
        );
        vm.prank(alice);
        market.buy(p, permit);

        IAgentOfferMarket.Lease memory lease = _lease(1);
        assertEq(lease.buyer, alice);
        assertEq(lease.campaignId, _campaign(alice));
        assertEq(lease.paidUSDC, FLOOR);
        assertEq(lease.startsAt, _now());
        assertEq(lease.endsAt, _now() + DURATION);
        assertEq(lease.nonce, 1);
        assertEq(usdc.balanceOf(alice), 0);
        assertEq(market.totalLeaseDeposits(), FLOOR);
        assertEq(market.totalClaimable(), 0);
        assertEq(market.minimumPrice(placementId, 1), 5_500_000);
        assertEq(market.minimumPrice(placementId, 0), FLOOR);
        _assertBooks(market);
    }

    function test_buy_belowTheFloorIsRefusedAndAboveItIsKept() public {
        IAgentOfferMarket.Purchase memory p = _purchase(market, alice, placementId, 0, FLOOR - 1);
        _expectBuyRevert(
            alice,
            p,
            _permit(market, p, alice),
            abi.encodeWithSelector(IAgentOfferMarket.AmountBelowMinimum.selector, FLOOR)
        );

        _buy(market, bob, placementId, 0, 9_000_000);
        assertEq(_lease(0).paidUSDC, 9_000_000);
        assertEq(market.minimumPrice(placementId, 0), 9_900_000);
    }

    function test_buyout_refundsTheUnusedShareAndCreditsTheEarnedShare() public {
        _buy(market, alice, placementId, 0, 9_000_000);
        skip(24 hours);

        IAgentOfferMarket.Purchase memory p = _purchase(market, bob, placementId, 0, 9_900_000);
        bytes memory permit = _permit(market, p, bob);
        _fund(market, bob, 9_900_000);

        // A third of the term used: 6 USDC back to Alice, 3 earned, of which 0.3 is the fee.
        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeaseSettled(
            placementId, 0, alice, 1, IAgentOfferMarket.SettleReason.BoughtOut, _now(), 6_000_000, 2_700_000, 300_000
        );
        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeasePurchased(
            placementId, 0, bob, _campaign(bob), 9_900_000, _now(), _now() + DURATION, 2
        );
        vm.prank(bob);
        market.buy(p, permit);

        assertEq(market.claimable(alice), 6_000_000);
        assertEq(market.claimable(payout), 2_700_000);
        assertEq(market.revenueOwed(), 300_000);
        assertEq(market.totalLeaseDeposits(), 9_900_000);

        // Bob's lease is a fresh full term; Alice's time is not inherited.
        IAgentOfferMarket.Lease memory lease = _lease(0);
        assertEq(lease.buyer, bob);
        assertEq(lease.startsAt, _now());
        assertEq(lease.endsAt, _now() + DURATION);
        assertEq(lease.nonce, 2);
        _assertBooks(market);
    }

    function test_buyout_minimumRoundsUp() public {
        _buy(market, alice, placementId, 0, 5_000_001);
        // 5_000_001 * 1.1 = 5_500_001.1, so the minimum is 5_500_002.
        assertEq(market.minimumPrice(placementId, 0), 5_500_002);

        IAgentOfferMarket.Purchase memory p = _purchase(market, bob, placementId, 0, 5_500_001);
        _expectBuyRevert(
            bob,
            p,
            _permit(market, p, bob),
            abi.encodeWithSelector(IAgentOfferMarket.AmountBelowMinimum.selector, 5_500_002)
        );

        _buy(market, bob, placementId, 0, 5_500_002);
        assertEq(_lease(0).buyer, bob);
        _assertBooks(market);
    }

    function test_buyout_inTheSameSecondRefundsEverything() public {
        _buy(market, alice, placementId, 0, FLOOR);
        _buy(market, bob, placementId, 0, 5_500_000);
        assertEq(market.claimable(alice), FLOOR);
        assertEq(market.claimable(payout), 0);
        assertEq(market.revenueOwed(), 0);
        _assertBooks(market);
    }

    function test_buy_oneSecondBeforeTheEndIsStillABuyout() public {
        _buy(market, alice, placementId, 0, 7_200_000);
        skip(DURATION - 1);
        assertEq(market.minimumPrice(placementId, 0), 7_920_000);

        _buy(market, bob, placementId, 0, 7_920_000);
        // One second of 259_200 left: 7_200_000 / 259_200 = 27.77..., rounded down to 27.
        assertEq(market.claimable(alice), 27);
        assertEq(market.claimable(payout) + market.revenueOwed(), 7_200_000 - 27);
        _assertBooks(market);
    }

    function test_buy_atTheExactSecondOfExpiryPaysTheFloorAndRefundsNothing() public {
        _buy(market, alice, placementId, 0, 7_200_000);
        skip(DURATION);
        assertEq(market.minimumPrice(placementId, 0), FLOOR);

        IAgentOfferMarket.Purchase memory p = _purchase(market, bob, placementId, 0, FLOOR);
        bytes memory permit = _permit(market, p, bob);
        _fund(market, bob, FLOOR);
        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeaseSettled(
            placementId, 0, alice, 1, IAgentOfferMarket.SettleReason.Expired, _now(), 0, 6_480_000, 720_000
        );
        vm.prank(bob);
        market.buy(p, permit);

        assertEq(market.claimable(alice), 0);
        assertEq(market.claimable(payout), 6_480_000);
        assertEq(market.revenueOwed(), 720_000);
        _assertBooks(market);
    }

    function test_buy_settlesAStaleSlotItself() public {
        _buy(market, alice, placementId, 0, FLOOR);
        skip(DURATION + 30 days);

        // Nobody settled the run-out lease; the purchase does it, charged only to its own end.
        IAgentOfferMarket.Purchase memory p = _purchase(market, bob, placementId, 0, FLOOR);
        bytes memory permit = _permit(market, p, bob);
        _fund(market, bob, FLOOR);
        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeaseSettled(
            placementId, 0, alice, 1, IAgentOfferMarket.SettleReason.Expired, START + DURATION, 0, 4_500_000, 500_000
        );
        vm.prank(bob);
        market.buy(p, permit);
        assertEq(_lease(0).nonce, 2);
        _assertBooks(market);
    }

    function test_settleExpired_creditsEverythingOnceAndAnyoneMayCall() public {
        _buy(market, alice, placementId, 0, 6_000_000);
        skip(DURATION);

        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeaseSettled(
            placementId, 0, alice, 1, IAgentOfferMarket.SettleReason.Expired, _now(), 0, 5_400_000, 600_000
        );
        vm.prank(stranger);
        market.settleExpired(placementId, 0);

        IAgentOfferMarket.Lease memory lease = _lease(0);
        assertEq(lease.buyer, address(0));
        assertEq(lease.paidUSDC, 0);
        assertEq(lease.endsAt, 0);
        assertEq(lease.nonce, 1);
        assertEq(market.claimable(payout), 5_400_000);
        assertEq(market.revenueOwed(), 600_000);
        assertEq(market.minimumPrice(placementId, 0), FLOOR);

        // Settling again, or settling a slot never sold, changes nothing and emits nothing.
        vm.recordLogs();
        market.settleExpired(placementId, 0);
        market.settleExpired(placementId, 1);
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(market.claimable(payout), 5_400_000);
        assertEq(market.revenueOwed(), 600_000);
        _assertBooks(market);
    }

    function test_terminate_isPublisherOnlyAndOnce() public {
        vm.expectRevert(IAgentOfferMarket.NotPublisher.selector);
        vm.prank(payout);
        market.terminatePlacement(placementId);

        vm.expectEmit(address(market));
        emit IAgentOfferMarket.PlacementTerminated(placementId, _now());
        vm.prank(publisher);
        market.terminatePlacement(placementId);
        assertEq(market.getPlacement(placementId).terminatedAt, _now());

        vm.expectRevert(IAgentOfferMarket.AlreadyTerminated.selector);
        vm.prank(publisher);
        market.terminatePlacement(placementId);
    }

    function test_terminate_closesBuying() public {
        vm.prank(publisher);
        market.terminatePlacement(placementId);

        IAgentOfferMarket.Purchase memory p = _purchase(market, alice, placementId, 0, FLOOR);
        _expectBuyRevert(
            alice, p, _permit(market, p, alice), abi.encodeWithSelector(IAgentOfferMarket.AlreadyTerminated.selector)
        );
        vm.expectRevert(IAgentOfferMarket.AlreadyTerminated.selector);
        market.minimumPrice(placementId, 0);
    }

    function test_terminate_refundsFromItsOwnMomentHoweverLateTheSettlement() public {
        _buy(market, alice, placementId, 0, 7_200_000);
        skip(12 hours);
        _buy(market, bob, placementId, 1, 7_200_000);
        skip(6 hours);
        vm.prank(publisher);
        market.terminatePlacement(placementId);
        uint64 terminatedAt = _now();

        skip(30 days);
        // Alice used 18 of 72 hours, Bob 6 of 72.
        vm.expectEmit(address(market));
        emit IAgentOfferMarket.LeaseSettled(
            placementId,
            0,
            alice,
            1,
            IAgentOfferMarket.SettleReason.Terminated,
            terminatedAt,
            5_400_000,
            1_620_000,
            180_000
        );
        vm.prank(stranger);
        market.settleTerminated(placementId, 0);
        market.settleTerminated(placementId, 1);

        assertEq(market.claimable(alice), 5_400_000);
        assertEq(market.claimable(bob), 6_600_000);
        assertEq(market.claimable(payout), 1_620_000 + 540_000);
        assertEq(market.revenueOwed(), 180_000 + 60_000);
        assertEq(market.totalLeaseDeposits(), 0);

        // Again, and on a slot never sold: nothing changes.
        vm.recordLogs();
        market.settleTerminated(placementId, 0);
        market.settleTerminated(placementId, 2);
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(_lease(0).nonce, 1);
        _assertBooks(market);
    }

    function test_terminate_leavesALeaseThatRanOutBeforeItFullyEarned() public {
        _buy(market, alice, placementId, 0, FLOOR);
        skip(DURATION + 1 hours);
        vm.prank(publisher);
        market.terminatePlacement(placementId);

        market.settleTerminated(placementId, 0);
        assertEq(market.claimable(alice), 0);
        assertEq(market.claimable(payout), 4_500_000);
        _assertBooks(market);
    }

    function test_changedTerms_terminateThenCreateANewPlacement() public {
        _buy(market, alice, placementId, 0, FLOOR);
        skip(1 days);
        vm.startPrank(publisher);
        market.terminatePlacement(placementId);
        uint256 next = market.createPlacement(SOURCE, _terms(5, 24 hours, 2_000, 1_000_000), "ipfs://v2");
        vm.stopPrank();

        _buy(market, bob, next, 4, 1_000_000);
        assertEq(market.minimumPrice(next, 4), 1_200_000);
        market.settleTerminated(placementId, 0);
        assertEq(market.claimable(alice), 3_333_333);
        _assertBooks(market);
    }

    function test_claim_sendsAllTheCallersCreditOnceToItsRecipient() public {
        _buy(market, alice, placementId, 0, FLOOR);
        _buy(market, bob, placementId, 0, 5_500_000);
        address elsewhere = makeAddr("elsewhere");

        vm.expectEmit(address(market));
        emit IAgentOfferMarket.Claimed(alice, elsewhere, FLOOR);
        vm.prank(alice);
        assertEq(market.claim(elsewhere), FLOOR);
        assertEq(usdc.balanceOf(elsewhere), FLOOR);
        assertEq(market.claimable(alice), 0);
        assertEq(market.totalClaimable(), 0);

        vm.expectRevert(IAgentOfferMarket.NothingOwed.selector);
        vm.prank(alice);
        market.claim(alice);
        _assertBooks(market);
    }

    /// @dev The operator pushes the first fee and the factory's owner the second, each with the same
    ///      effects: all of it into staking, tagged, with no allowance left behind.
    function test_pushRevenue_depositsAllOwedTaggedForTheOperatorAndTheOwner() public {
        address[2] memory senders = [operator, admin];
        for (uint16 slot; slot < senders.length; ++slot) {
            _buy(market, alice, placementId, slot, 6_000_000);
            skip(DURATION);
            market.settleExpired(placementId, slot);

            vm.expectEmit(address(market));
            emit IAgentOfferMarket.RevenuePushed(senders[slot], 600_000);
            vm.prank(senders[slot]);
            assertEq(market.pushRevenue(), 600_000);
            assertEq(usdc.balanceOf(address(staking)), 600_000 * (uint256(slot) + 1));
            assertEq(staking.lastSourceTag(), FEE_TAG);
            assertEq(staking.lastSourceRef(), bytes32(uint256(uint160(address(market)))));
            assertEq(usdc.allowance(address(market), address(staking)), 0);
            assertEq(market.revenueOwed(), 0);

            vm.expectRevert(IAgentOfferMarket.NothingOwed.selector);
            vm.prank(senders[slot]);
            market.pushRevenue();
            _assertBooks(market);
        }
    }

    /// @dev A stranger, the market's publisher (which is not the operator) and its payout wallet
    ///      are refused, and the fee stays owed.
    function test_pushRevenue_refusesEveryoneButTheOperatorAndTheOwner() public {
        _buy(market, alice, placementId, 0, 6_000_000);
        skip(DURATION);
        market.settleExpired(placementId, 0);

        address[3] memory refused = [stranger, publisher, payout];
        for (uint256 i; i < refused.length; ++i) {
            vm.expectRevert(IAgentOfferMarket.NotStakingSender.selector);
            vm.prank(refused[i]);
            market.pushRevenue();
        }
        assertEq(market.revenueOwed(), 600_000);
        assertEq(usdc.balanceOf(address(staking)), 0);
        _assertBooks(market);
    }

    /// @dev Any payment, any step, any moment of a buyout: the refund is the unused share rounded
    ///      down, never more than was paid, and refund, earnings and fee add up to the payment.
    function testFuzz_buyout_splitsThePaymentExactly(uint256 paid, uint256 elapsed, uint16 bump, uint16 fee) public {
        paid = bound(paid, FLOOR, 1e15);
        elapsed = bound(elapsed, 0, DURATION - 1);
        bump = uint16(bound(bump, 1, 10_000));
        fee = uint16(bound(fee, 0, 2_000));
        AgentOfferMarket m = _marketWithFee(fee);
        vm.prank(publisher);
        uint256 id = m.createPlacement(SOURCE, _terms(1, DURATION, bump, FLOOR), "");

        _buy(m, alice, id, 0, paid);
        skip(elapsed);
        uint256 minimum = m.minimumPrice(id, 0);
        _buy(m, bob, id, 0, minimum);

        uint256 refund = m.claimable(alice);
        uint256 earned = paid - refund;
        assertLe(refund, paid);
        assertEq(refund, (paid * (DURATION - elapsed)) / DURATION);
        assertEq(m.revenueOwed(), (earned * fee) / 10_000);
        assertEq(refund + m.claimable(payout) + m.revenueOwed(), paid);
        _assertBooks(m);
    }

    /// @dev The buyout minimum is the smallest whole amount at least the step above the payment.
    function testFuzz_minimum_isTheStepRoundedUp(uint256 paid, uint16 bump, uint256 elapsed) public {
        paid = bound(paid, FLOOR, type(uint128).max / 2);
        bump = uint16(bound(bump, 1, 10_000));
        elapsed = bound(elapsed, 0, DURATION - 1);
        vm.prank(publisher);
        uint256 id = market.createPlacement(SOURCE, _terms(1, DURATION, bump, FLOOR), "");
        _buy(market, alice, id, 0, paid);
        skip(elapsed);

        uint256 minimum = market.minimumPrice(id, 0);
        uint256 target = paid * (10_000 + uint256(bump));
        assertGe(minimum * 10_000, target);
        assertLt((minimum - 1) * 10_000, target);
        assertGt(minimum, paid);

        if (minimum <= type(uint128).max) {
            IAgentOfferMarket.Purchase memory p = _purchase(market, bob, id, 0, minimum - 1);
            _expectBuyRevert(
                bob,
                p,
                _permit(market, p, bob),
                abi.encodeWithSelector(IAgentOfferMarket.AmountBelowMinimum.selector, minimum)
            );
            _buy(market, bob, id, 0, minimum);
            assertEq(market.getLease(id, 0).buyer, bob);
        }
    }

    /// @dev Termination charges every lease up to the termination, however long settling waits.
    function testFuzz_terminate_refundsFromTheFrozenMoment(uint256 paid, uint256 before, uint256 later) public {
        paid = bound(paid, FLOOR, 1e15);
        before = bound(before, 0, 2 * uint256(DURATION));
        later = bound(later, 0, 365 days);
        _buy(market, alice, placementId, 0, paid);
        skip(before);
        vm.prank(publisher);
        market.terminatePlacement(placementId);
        skip(later);
        market.settleTerminated(placementId, 0);

        uint256 left = before >= DURATION ? 0 : DURATION - before;
        assertEq(market.claimable(alice), (paid * left) / DURATION);
        assertEq(market.claimable(alice) + market.claimable(payout) + market.revenueOwed(), paid);
        _assertBooks(market);
    }

    /// @dev A second market from a factory with another fee, sharing the same token.
    function _marketWithFee(uint16 fee) internal returns (AgentOfferMarket m) {
        AgentOfferFactory priced = new AgentOfferFactory(admin, operator, publisher, staking, fee);
        vm.prank(publisher);
        m = AgentOfferMarket(priced.createMarket(payout));
    }
}
