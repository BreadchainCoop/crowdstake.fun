// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IBeacon} from "@openzeppelin/contracts/proxy/beacon/IBeacon.sol";

/// @notice Proposed NEW-alpha custody beacon. No owner and no upgrade entrypoint.
/// @dev Existing beacons/deployments are unaffected. Selecting this architecture requires
///      approval before publication; external asset/vault upgrade trust remains unchanged.
contract AlphaFixedBeacon is IBeacon {
    error InvalidImplementation();
    address public immutable implementation;

    constructor(address implementation_) {
        if (implementation_.code.length == 0) revert InvalidImplementation();
        implementation = implementation_;
    }
}
