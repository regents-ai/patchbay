// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {AgentOfferStakingPayout} from "../src/AgentOfferStakingPayout.sol";
import {AgentOfferMarket} from "../src/AgentOfferMarket.sol";
import {AgentOfferBase, FreezableUSDC} from "./AgentOfferTestKit.sol";

abstract contract StakingPayoutBase is AgentOfferBase {
    AgentOfferStakingPayout internal earnings;
    uint256 internal placementId;

    /// @dev The payout contract for the factory's Patchbay market, then the market naming it.
    function _deployPayoutAndMarket() internal {
        earnings = new AgentOfferStakingPayout(factory, publisher);
        payout = address(earnings);
        vm.prank(publisher);
        market = AgentOfferMarket(factory.createMarket(payout));
        placementId = _patchbayPlacement(market);
    }

    /// @dev A lease on slot `slot` paying `amount`, run to its end and settled, so the payout
    ///      contract is credited the amount less the 10% fee. Returns that credit.
    function _earn(uint16 slot, uint256 amount) internal returns (uint256 credited) {
        uint256 before = market.claimable(payout);
        _buy(market, makeAddr("advertiser"), placementId, slot, amount);
        skip(DURATION);
        market.settleExpired(placementId, slot);
        credited = market.claimable(payout) - before;
    }

    function _ref() internal view returns (bytes32) {
        return bytes32(uint256(uint160(address(market))));
    }
}

contract AgentOfferStakingPayoutTest is StakingPayoutBase {
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        _deployFactory(new FreezableUSDC());
        _deployPayoutAndMarket();
    }

    function test_constructor_fixesTheMarketTheFactoryWillCreate() public {
        address later = makeAddr("later-publisher");
        address predicted = factory.predictMarket(later);
        assertEq(predicted.code.length, 0, "no market yet");

        AgentOfferStakingPayout fresh = new AgentOfferStakingPayout(factory, later);
        assertEq(address(fresh.factory()), address(factory));
        assertEq(address(fresh.market()), predicted);
        assertEq(address(fresh.usdc()), BASE_USDC);
        assertEq(address(fresh.staking()), address(factory.staking()));

        vm.prank(admin);
        factory.setPublisherAllowed(later, true);
        vm.prank(later);
        AgentOfferMarket created = AgentOfferMarket(factory.createMarket(address(fresh)));
        assertEq(address(created), address(fresh.market()));
        assertEq(created.payout(), address(fresh));
    }

    function test_patchbayMarketPaysThisContractAndPushesItsFeeToTheSameStaking() public view {
        assertEq(address(earnings.market()), factory.marketOf(publisher));
        assertEq(market.payout(), address(earnings));
        assertEq(address(earnings.staking()), address(market.staking()));
        assertEq(address(earnings.usdc()), address(market.usdc()));
        assertTrue(earnings.SOURCE_TAG() != market.SOURCE_TAG(), "tags tell the share from the fee");
    }

    /// @dev The operator pushes the first earnings and the factory's owner the second, each with the
    ///      same effects: all of it into staking, tagged, with nothing left behind.
    function test_pushEarnings_depositsEverythingOwedTaggedForTheOperatorAndTheOwner() public {
        address[2] memory senders = [operator, admin];
        for (uint16 slot; slot < senders.length; ++slot) {
            assertEq(_earn(slot, 6_000_000), 5_400_000);

            vm.expectEmit(address(earnings));
            emit AgentOfferStakingPayout.EarningsPushed(senders[slot], 5_400_000, 5_400_000);
            vm.prank(senders[slot]);
            assertEq(earnings.pushEarnings(), 5_400_000);

            assertEq(staking.lastSourceTag(), PAYOUT_TAG);
            assertEq(staking.lastSourceRef(), _ref());
            assertEq(market.claimable(address(earnings)), 0);
            assertEq(usdc.balanceOf(address(earnings)), 0);
            assertEq(usdc.allowance(address(earnings), address(staking)), 0);

            // The fee goes in on its own push, under its own tag; together they are all that was
            // earned.
            vm.prank(senders[slot]);
            assertEq(market.pushRevenue(), 600_000);
            assertEq(staking.lastSourceTag(), FEE_TAG);
            assertEq(usdc.balanceOf(address(staking)), 6_000_000 * (uint256(slot) + 1));
            _assertBooks(market);
        }
    }

    /// @dev A stranger, Patchbay's publisher (which is not the operator) and the payout contract
    ///      itself are refused, and the earnings stay owed in the market.
    function test_pushEarnings_refusesEveryoneButTheOperatorAndTheOwner() public {
        uint256 owed = _earn(0, 6_000_000);

        address[3] memory refused = [stranger, publisher, address(earnings)];
        for (uint256 i; i < refused.length; ++i) {
            vm.expectRevert(AgentOfferStakingPayout.NotStakingSender.selector);
            vm.prank(refused[i]);
            earnings.pushEarnings();
        }
        assertEq(market.claimable(address(earnings)), owed);
        assertEq(usdc.balanceOf(address(staking)), 0);
        _assertBooks(market);
    }

    /// @dev The operator key is replaced: from then on the old one is refused and the new one pushes.
    function test_pushEarnings_followsTheOperatorTheOwnerSets() public {
        address newOperator = makeAddr("new-operator");
        uint256 owed = _earn(0, 6_000_000);
        vm.prank(admin);
        factory.setOperator(newOperator);

        vm.expectRevert(AgentOfferStakingPayout.NotStakingSender.selector);
        vm.prank(operator);
        earnings.pushEarnings();

        vm.prank(newOperator);
        assertEq(earnings.pushEarnings(), owed);
        assertEq(usdc.balanceOf(address(staking)), owed);
    }

    function test_aPausedStakingContractLeavesTheEarningsOwedInTheMarket() public {
        uint256 owed = _earn(0, 6_000_000);
        uint256 marketHeld = usdc.balanceOf(address(market));
        staking.setPaused(true);

        vm.expectRevert("PAUSED");
        vm.prank(operator);
        earnings.pushEarnings();
        assertEq(market.claimable(address(earnings)), owed);
        assertEq(usdc.balanceOf(address(market)), marketHeld);
        assertEq(usdc.balanceOf(address(earnings)), 0);
        assertEq(usdc.allowance(address(earnings), address(staking)), 0);
        _assertBooks(market);

        staking.setPaused(false);
        vm.prank(operator);
        assertEq(earnings.pushEarnings(), owed);
        assertEq(market.claimable(address(earnings)), 0);
    }
}
