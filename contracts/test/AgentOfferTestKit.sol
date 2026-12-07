// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {FreezableUSDC, RecordingStaking} from "../script/OffersLab.sol";
import {AgentOfferFactory} from "../src/AgentOfferFactory.sol";
import {AgentOfferMarket} from "../src/AgentOfferMarket.sol";
import {IAgentOfferMarket} from "../src/IAgentOfferMarket.sol";

/// @notice Shared deployment, numbers, signing and the books check every suite here uses.
/// @dev The factory only deploys on Base mainnet with code at Circle's USDC address, so every
///      suite sets the chain id to 8453 and places a stand-in token's code at that address.
abstract contract AgentOfferBase is Test {
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    uint64 internal constant START = 1_800_000_000;
    uint16 internal constant FEE_BPS = 1_000;
    uint16 internal constant CAPACITY = 3;
    uint32 internal constant DURATION = 72 hours;
    uint16 internal constant BUMP_BPS = 1_000;
    /// @dev Five USDC.
    uint128 internal constant FLOOR = 5_000_000;
    bytes32 internal constant FEE_TAG = "agent.offers";
    bytes32 internal constant PAYOUT_TAG = "agent.offers.payout";
    bytes32 internal constant SOURCE = keccak256("patchbay.help");
    bytes32 internal constant POLICY = keccak256("patchbay-policy-v1");

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant PERMIT_TYPEHASH = keccak256(
        "EligibilityPermit(uint256 placementId,uint16 slot,bytes32 sourceId,address buyer,bytes32 campaignId,bytes32 policyHash,uint128 amountUSDC,uint64 expectedLeaseNonce,uint64 deadline)"
    );

    FreezableUSDC internal usdc;
    RecordingStaking internal staking;
    AgentOfferFactory internal factory;
    AgentOfferMarket internal market;

    /// @dev The factory's owner, standing in for the Safe.
    address internal admin = makeAddr("admin");
    /// @dev The factory's operator: with the owner, the only address that may send to staking.
    address internal operator = makeAddr("operator");
    address internal publisher;
    uint256 internal publisherKey;
    address internal payout = makeAddr("payout");

    /// @dev `_deployFactory`, then Patchbay's market created with its payout wallet.
    function _deploy(FreezableUSDC tokenCode) internal {
        _deployFactory(tokenCode);
        vm.prank(publisher);
        market = AgentOfferMarket(factory.createMarket(payout));
    }

    /// @dev `_baseChain`, then a factory with a 10% fee and the kit's operator that admits Patchbay;
    ///      no market yet.
    function _deployFactory(FreezableUSDC tokenCode) internal {
        _baseChain(tokenCode);
        factory = new AgentOfferFactory(admin, operator, publisher, staking, FEE_BPS);
    }

    /// @dev Chain 8453, Patchbay's publisher key, a stand-in USDC at Circle's address and the staking
    ///      stand-in; nothing of the offer contracts yet.
    function _baseChain(FreezableUSDC tokenCode) internal {
        vm.chainId(8453);
        vm.warp(START);
        (publisher, publisherKey) = makeAddrAndKey("publisher");
        vm.etch(BASE_USDC, address(tokenCode).code);
        usdc = FreezableUSDC(BASE_USDC);
        staking = new RecordingStaking(IERC20(BASE_USDC));
    }

    function _terms(uint16 capacity, uint32 duration, uint16 bump, uint128 floor)
        internal
        pure
        returns (IAgentOfferMarket.PlacementTerms memory)
    {
        return IAgentOfferMarket.PlacementTerms({
            capacity: capacity, durationSeconds: duration, minBumpBps: bump, floorUSDC: floor, policyHash: POLICY
        });
    }

    /// @dev Patchbay's placement: three slots, 72 hours, 10% step, five USDC floor.
    function _patchbayPlacement(AgentOfferMarket m) internal returns (uint256) {
        vm.prank(m.publisher());
        return m.createPlacement(SOURCE, _terms(CAPACITY, DURATION, BUMP_BPS, FLOOR), "ipfs://placement");
    }

    function _campaign(address buyer) internal pure returns (bytes32) {
        return keccak256(abi.encode("campaign", buyer));
    }

    /// @dev A purchase of `slot` at the slot's current nonce, valid for an hour.
    function _purchase(AgentOfferMarket m, address buyer, uint256 placementId, uint16 slot, uint256 amount)
        internal
        view
        returns (IAgentOfferMarket.Purchase memory)
    {
        return IAgentOfferMarket.Purchase({
            placementId: placementId,
            slot: slot,
            campaignId: _campaign(buyer),
            amountUSDC: SafeCast.toUint128(amount),
            expectedLeaseNonce: m.getLease(placementId, slot).nonce,
            deadline: SafeCast.toUint64(vm.getBlockTimestamp() + 1 hours)
        });
    }

    /// @dev The admission digest, built here from the EIP-712 rules rather than read from the
    ///      market, so a mistake in the market's own hashing shows up as a failed purchase.
    function _digest(AgentOfferMarket m, IAgentOfferMarket.Purchase memory p, address buyer)
        internal
        view
        returns (bytes32)
    {
        IAgentOfferMarket.Placement memory placement = m.getPlacement(p.placementId);
        bytes32 domain = keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256("AgentOfferMarket"), keccak256("1"), block.chainid, address(m))
        );
        bytes memory head = abi.encode(PERMIT_TYPEHASH, p.placementId, p.slot, placement.sourceId, buyer);
        bytes memory tail =
            abi.encode(p.campaignId, placement.terms.policyHash, p.amountUSDC, p.expectedLeaseNonce, p.deadline);
        return keccak256(abi.encodePacked("\x19\x01", domain, keccak256(bytes.concat(head, tail))));
    }

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev The publisher's admission of `buyer`'s purchase on market `m`.
    function _permit(AgentOfferMarket m, IAgentOfferMarket.Purchase memory p, address buyer)
        internal
        view
        returns (bytes memory)
    {
        return _sign(publisherKey, _digest(m, p, buyer));
    }

    function _fund(AgentOfferMarket m, address buyer, uint256 amount) internal {
        usdc.mint(buyer, amount);
        vm.prank(buyer);
        usdc.approve(address(m), amount);
    }

    /// @dev Funds, admits and makes a purchase for `buyer`.
    function _buy(AgentOfferMarket m, address buyer, uint256 placementId, uint16 slot, uint256 amount)
        internal
        returns (IAgentOfferMarket.Purchase memory p)
    {
        p = _purchase(m, buyer, placementId, slot, amount);
        bytes memory permit = _permit(m, p, buyer);
        _fund(m, buyer, amount);
        vm.prank(buyer);
        m.buy(p, permit);
    }

    /// @dev Every unit the market holds backs an unsettled lease, a credit or revenue owed, and
    ///      nothing else: no USDC is sent to the market directly in these suites.
    function _assertBooks(AgentOfferMarket m) internal view {
        assertEq(usdc.balanceOf(address(m)), m.totalLeaseDeposits() + m.totalClaimable() + m.revenueOwed(), "books");
    }
}
