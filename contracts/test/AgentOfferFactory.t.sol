// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {AgentOfferFactory} from "../src/AgentOfferFactory.sol";
import {AgentOfferMarket} from "../src/AgentOfferMarket.sol";
import {IAgentOfferMarket} from "../src/IAgentOfferMarket.sol";
import {AgentOfferBase, FreezableUSDC} from "./AgentOfferTestKit.sol";

contract AgentOfferFactoryTest is AgentOfferBase {
    address internal other = makeAddr("other-publisher");
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        _deploy(new FreezableUSDC());
    }

    function test_constructor_pinsBaseUsdcAndAdmitsPatchbay() public {
        assertEq(factory.BASE_USDC(), BASE_USDC);
        assertEq(factory.owner(), admin);
        assertEq(factory.operator(), operator);
        assertEq(address(factory.staking()), address(staking));
        assertEq(factory.feeBps(), FEE_BPS);
        assertTrue(factory.publisherAllowed(publisher));
        assertFalse(factory.publisherAllowed(other));
        assertGt(factory.implementation().code.length, 0);

        vm.expectEmit();
        emit AgentOfferFactory.OperatorSet(stranger);
        vm.expectEmit();
        emit AgentOfferFactory.PublisherAllowed(other, true);
        new AgentOfferFactory(admin, stranger, other, staking, 2_000);
        new AgentOfferFactory(admin, operator, other, staking, 0);
    }

    function test_setPublisherAllowed_isOwnerOnly() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, publisher));
        vm.prank(publisher);
        factory.setPublisherAllowed(other, true);

        vm.expectRevert(AgentOfferFactory.InvalidConfiguration.selector);
        vm.prank(admin);
        factory.setPublisherAllowed(address(0), true);

        vm.expectEmit(address(factory));
        emit AgentOfferFactory.PublisherAllowed(other, true);
        vm.prank(admin);
        factory.setPublisherAllowed(other, true);
        assertTrue(factory.publisherAllowed(other));
    }

    function test_ownership_handsOverInTwoSteps() public {
        vm.prank(admin);
        factory.transferOwnership(other);
        assertEq(factory.owner(), admin);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        vm.prank(stranger);
        factory.acceptOwnership();

        vm.prank(other);
        factory.acceptOwnership();
        assertEq(factory.owner(), other);
    }

    function test_setOperator_isOwnerOnly() public {
        address[3] memory notOwners = [operator, publisher, stranger];
        for (uint256 i; i < notOwners.length; ++i) {
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, notOwners[i]));
            vm.prank(notOwners[i]);
            factory.setOperator(other);
        }
        assertEq(factory.operator(), operator);

        vm.expectRevert(AgentOfferFactory.InvalidConfiguration.selector);
        vm.prank(admin);
        factory.setOperator(address(0));
        assertEq(factory.operator(), operator);
    }

    /// @dev The operator key is replaced: from then on the old one is refused and the new one, and
    ///      still the owner, push the fee.
    function test_setOperator_replacesWhoMayPushTheFee() public {
        address newOperator = makeAddr("new-operator");
        uint256 id = _patchbayPlacement(market);
        _buy(market, makeAddr("alice"), id, 0, FLOOR);
        _buy(market, makeAddr("alice"), id, 1, FLOOR);
        skip(DURATION);
        market.settleExpired(id, 0);

        vm.expectEmit(address(factory));
        emit AgentOfferFactory.OperatorSet(newOperator);
        vm.prank(admin);
        factory.setOperator(newOperator);
        assertEq(factory.operator(), newOperator);
        assertFalse(factory.maySendToStaking(operator));

        vm.expectRevert(IAgentOfferMarket.NotStakingSender.selector);
        vm.prank(operator);
        market.pushRevenue();

        vm.prank(newOperator);
        assertEq(market.pushRevenue(), FLOOR / 10);

        market.settleExpired(id, 1);
        vm.prank(admin);
        assertEq(market.pushRevenue(), FLOOR / 10);
        assertEq(usdc.balanceOf(address(staking)), 2 * (FLOOR / 10));
        _assertBooks(market);
    }

    function test_createMarket_atThePredictedAddressSetUpInTheSameCall() public {
        vm.prank(admin);
        factory.setPublisherAllowed(other, true);
        address predicted = factory.predictMarket(other);
        assertEq(predicted.code.length, 0);
        address otherPayout = makeAddr("other-payout");

        vm.expectEmit(address(factory));
        emit AgentOfferFactory.MarketCreated(other, predicted, otherPayout);
        vm.expectEmit(predicted);
        emit IAgentOfferMarket.MarketInitialized(other, otherPayout, BASE_USDC, address(staking), FEE_BPS);
        vm.prank(other);
        AgentOfferMarket created = AgentOfferMarket(factory.createMarket(otherPayout));

        assertEq(address(created), predicted);
        assertEq(factory.marketOf(other), predicted);
        assertEq(address(created.usdc()), BASE_USDC);
        assertEq(created.publisher(), other);
        assertEq(created.payout(), otherPayout);
        assertEq(address(created.staking()), address(staking));
        assertEq(created.feeBps(), FEE_BPS);

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        created.initialize(
            IAgentOfferMarket.Init({usdc: usdc, publisher: stranger, payout: stranger, staking: staking, feeBps: 0})
        );
    }

    function test_createMarket_onceEachAndOnlyForAdmittedPublishers() public {
        vm.expectRevert(AgentOfferFactory.PublisherNotAllowed.selector);
        vm.prank(other);
        factory.createMarket(payout);

        vm.expectRevert(AgentOfferFactory.MarketAlreadyExists.selector);
        vm.prank(publisher);
        factory.createMarket(payout);

        vm.prank(admin);
        factory.setPublisherAllowed(other, true);
        address itsOwnMarket = factory.predictMarket(other);
        vm.startPrank(other);
        vm.expectRevert(AgentOfferFactory.InvalidConfiguration.selector);
        factory.createMarket(address(0));
        vm.expectRevert(AgentOfferFactory.InvalidConfiguration.selector);
        factory.createMarket(itsOwnMarket);
        vm.stopPrank();
    }

    function test_removingAPublisherLeavesItsMarketRunning() public {
        uint256 id = _patchbayPlacement(market);
        _buy(market, makeAddr("alice"), id, 0, FLOOR);

        vm.prank(admin);
        factory.setPublisherAllowed(publisher, false);
        assertFalse(factory.publisherAllowed(publisher));

        skip(1 hours);
        _buy(market, makeAddr("bob"), id, 0, 5_500_000);
        vm.prank(makeAddr("alice"));
        assertGt(market.claim(makeAddr("alice")), 0);
        _assertBooks(market);
    }

    function test_aZeroFeeMarketKeepsNothingForStaking() public {
        AgentOfferFactory free = new AgentOfferFactory(admin, operator, publisher, staking, 0);
        vm.prank(publisher);
        AgentOfferMarket freeMarket = AgentOfferMarket(free.createMarket(payout));
        uint256 id = _patchbayPlacement(freeMarket);

        _buy(freeMarket, makeAddr("alice"), id, 0, FLOOR);
        skip(DURATION);
        freeMarket.settleExpired(id, 0);
        assertEq(freeMarket.claimable(payout), FLOOR);
        assertEq(freeMarket.revenueOwed(), 0);
        vm.expectRevert(IAgentOfferMarket.NothingOwed.selector);
        vm.prank(operator);
        freeMarket.pushRevenue();
    }
}
