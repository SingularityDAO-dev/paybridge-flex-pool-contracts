// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IYieldStrategy} from "./interfaces/IFlexPool.sol";

/**
 * @title MockYieldStrategy
 * @notice Mock strategy for testing - simulates yield generation
 */
contract MockYieldStrategy is IYieldStrategy {
    using SafeERC20 for IERC20;

    IERC20 public asset;
    uint256 public totalDeposited;
    uint256 public yieldPerSecond;
    uint256 public lastUpdateTime;
    uint256 public accumulatedYield;
    uint256 public _estimatedAPY;
    
    address public vault;
    bool public active;

    event Deposited(uint256 amount);
    event Withdrawn(uint256 amount);
    event YieldHarvested(uint256 amount);

    error OnlyVault();
    error ZeroAmount();
    error InsufficientBalance();

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    constructor(address asset_, address vault_, uint256 apyBps) {
        asset = IERC20(asset_);
        vault = vault_;
        _estimatedAPY = apyBps;
        active = true;
        lastUpdateTime = block.timestamp;
    }

    function deposit(uint256 amount) external onlyVault returns (uint256) {
        if (amount == 0) revert ZeroAmount();
        
        _updateYield();
        
        asset.safeTransferFrom(msg.sender, address(this), amount);
        totalDeposited += amount;
        
        emit Deposited(amount);
        return amount;
    }

    function withdraw(uint256 amount) external onlyVault returns (uint256) {
        if (amount == 0) revert ZeroAmount();
        
        _updateYield();
        
        uint256 available = totalDeposited + accumulatedYield;
        if (amount > available) revert InsufficientBalance();
        
        // Withdraw from yield first, then principal
        if (amount <= accumulatedYield) {
            accumulatedYield -= amount;
        } else {
            uint256 fromPrincipal = amount - accumulatedYield;
            accumulatedYield = 0;
            totalDeposited -= fromPrincipal;
        }
        
        asset.safeTransfer(msg.sender, amount);
        
        emit Withdrawn(amount);
        return amount;
    }

    function harvest() external onlyVault returns (uint256) {
        _updateYield();
        
        uint256 yield = accumulatedYield;
        if (yield > 0) {
            accumulatedYield = 0;
            // Yield stays in contract, increases totalValue
            emit YieldHarvested(yield);
        }
        
        return yield;
    }

    function totalValue() external view returns (uint256) {
        return totalDeposited + accumulatedYield + _pendingYield();
    }

    function estimatedAPY() external view returns (uint256) {
        return _estimatedAPY;
    }

    function _updateYield() internal {
        uint256 pending = _pendingYield();
        if (pending > 0) {
            accumulatedYield += pending;
            lastUpdateTime = block.timestamp;
        }
    }

    function _pendingYield() internal view returns (uint256) {
        if (totalDeposited == 0 || yieldPerSecond == 0) return 0;
        
        uint256 elapsed = block.timestamp - lastUpdateTime;
        return yieldPerSecond * elapsed;
    }

    // Admin functions for testing
    function setYieldPerSecond(uint256 newRate) external onlyVault {
        _updateYield();
        yieldPerSecond = newRate;
    }

    function setAPY(uint256 apyBps) external onlyVault {
        _estimatedAPY = apyBps;
    }

    function simulateYield(uint256 amount) external onlyVault {
        accumulatedYield += amount;
    }
}
