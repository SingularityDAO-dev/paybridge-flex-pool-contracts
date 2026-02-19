// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {FlexVault} from "./FlexVault.sol";

contract FlexVaultFactory {
    event VaultCreated(
        address indexed vault,
        address indexed asset,
        string name,
        string symbol,
        address admin
    );

    address[] public allVaults;
    mapping(address => bool) public isVault;

    function createVault(
        address asset,
        string calldata name,
        string calldata symbol,
        uint256 depositCap,
        uint256 minDeposit,
        address admin
    ) external returns (address vault) {
        vault = address(new FlexVault(
            asset,
            name,
            symbol,
            depositCap,
            minDeposit,
            admin
        ));

        allVaults.push(vault);
        isVault[vault] = true;

        emit VaultCreated(vault, asset, name, symbol, admin);
    }

    function getVaultCount() external view returns (uint256) {
        return allVaults.length;
    }

    function getAllVaults() external view returns (address[] memory) {
        return allVaults;
    }
}
