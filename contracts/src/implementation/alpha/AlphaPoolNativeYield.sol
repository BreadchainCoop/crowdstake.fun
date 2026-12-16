// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {PoolNativeYield} from "../pool/PoolNativeYield.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626Yield} from "../../interfaces/IERC4626Yield.sol";
import {AlphaCustodyPolicy} from "./AlphaCustodyPolicy.sol";

/// @notice Opt-in local alpha. Donated payouts fail closed without proven period accrual.
/// @dev New instances only; does not alter any existing beacon or deployment.
contract AlphaPoolNativeYield is PoolNativeYield, AlphaCustodyPolicy {
    constructor(address asset_, address vault_) PoolNativeYield(asset_, vault_) AlphaCustodyPolicy(asset_) {
        if (IERC4626Yield(vault_).asset() != asset_) revert InvalidVaultAsset();
    }

    function proposeDailyOutflowLimit(uint256 limit) external onlyOwner {
        _proposeDailyOutflowLimit(limit);
    }

    function _distributionYieldAccrued() internal view override returns (uint256) {
        return _periodYieldAvailable(super._distributionYieldAccrued());
    }

    function _consumeDistributionYield(uint256 amount) internal override {
        _useDistributionPeriod(amount, super._distributionYieldAccrued());
    }

    function _consumeOutflow(uint256 amount) internal override {
        _useDailyOutflow(amount);
    }

    function _checkBacking() internal view override {
        uint256 shares = IERC20(address(SEXY_DAI)).balanceOf(address(this));
        if (SEXY_DAI.convertToAssets(shares) < totalSupply()) revert PrincipalNotBacked();
    }
}
