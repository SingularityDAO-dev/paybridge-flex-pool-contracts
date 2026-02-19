// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IFlexVault, IYieldStrategy} from "./interfaces/IFlexPool.sol";

contract FlexVault is ERC4626, ReentrancyGuard, Pausable, AccessControl {
    using SafeERC20 for IERC20;
    using Math for uint256;

    bytes32 public constant STRATEGY_MANAGER_ROLE = keccak256("STRATEGY_MANAGER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    bytes32 public constant PARAM_SETTER_ROLE = keccak256("PARAM_SETTER_ROLE");
    bytes32 public constant HARVESTER_ROLE = keccak256("HARVESTER_ROLE");

    struct Strategy {
        IYieldStrategy adapter;
        uint256 allocationBps; // Allocation in basis points
        uint256 invested;      // Amount currently invested
        bool active;
    }

    Strategy[] public strategies;
    mapping(address => bool) public approvedStrategies;

    uint256 public depositCap;
    uint256 public minDeposit;
    uint256 public totalInvested;
    uint256 public lastHarvestTimestamp;
    
    uint256 public constant BASIS_POINTS = 10000;
    uint256 public constant HARVEST_INTERVAL = 1 days;

    event StrategyAdded(address indexed strategy, uint256 allocationBps);
    event StrategyRemoved(address indexed strategy);
    event StrategyAllocationUpdated(address indexed strategy, uint256 oldAllocation, uint256 newAllocation);
    event Harvested(uint256 totalHarvested, uint256 newSharePrice);
    event DepositedToStrategy(address indexed strategy, uint256 amount);
    event WithdrawnFromStrategy(address indexed strategy, uint256 amount);
    event DepositCapUpdated(uint256 oldCap, uint256 newCap);
    event MinDepositUpdated(uint256 oldMin, uint256 newMin);

    error ZeroAmount();
    error DepositCapExceeded(uint256 requested, uint256 available);
    error BelowMinimumDeposit(uint256 provided, uint256 minimum);
    error InvalidAllocation();
    error StrategyAlreadyAdded();
    error StrategyNotFound();
    error HarvestTooFrequent();
    error NoStrategiesConfigured();
    error TotalAllocationExceeds100Percent();

    constructor(
        address asset_,
        string memory name_,
        string memory symbol_,
        uint256 depositCap_,
        uint256 minDeposit_,
        address admin
    ) ERC4626(IERC20(asset_)) ERC20(name_, symbol_) {
        depositCap = depositCap_;
        minDeposit = minDeposit_;
        
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(STRATEGY_MANAGER_ROLE, admin);
        _grantRole(PAUSER_ROLE, admin);
        _grantRole(PARAM_SETTER_ROLE, admin);
        _grantRole(HARVESTER_ROLE, admin);
    }

    // ============ ERC-4626 Overrides ============

    function deposit(uint256 assets, address receiver) 
        public 
        override 
        nonReentrant 
        whenNotPaused 
        returns (uint256 shares 
    ) {
        if (assets == 0) revert ZeroAmount();
        if (assets < minDeposit) revert BelowMinimumDeposit(assets, minDeposit);
        if (totalAssets() + assets > depositCap) revert DepositCapExceeded(assets, depositCap - totalAssets());

        shares = super.deposit(assets, receiver);
        
        // Auto-deploy to strategies based on allocations
        _deployToStrategies(assets);
    }

    function mint(uint256 shares, address receiver) 
        public 
        override 
        nonReentrant 
        whenNotPaused 
        returns (uint256 assets) 
    {
        assets = previewMint(shares);
        if (assets < minDeposit) revert BelowMinimumDeposit(assets, minDeposit);
        if (totalAssets() + assets > depositCap) revert DepositCapExceeded(assets, depositCap - totalAssets());

        assets = super.mint(shares, receiver);
        
        // Auto-deploy to strategies
        _deployToStrategies(assets);
    }

    function withdraw(uint256 assets, address receiver, address owner) 
        public 
        override 
        nonReentrant 
        returns (uint256 shares) 
    {
        // Withdraw from strategies first if needed
        uint256 vaultBalance = IERC20(asset()).balanceOf(address(this));
        if (assets > vaultBalance) {
            _withdrawFromStrategies(assets - vaultBalance);
        }

        shares = super.withdraw(assets, receiver, owner);
    }

    function redeem(uint256 shares, address receiver, address owner) 
        public 
        override 
        nonReentrant 
        returns (uint256 assets) 
    {
        assets = previewRedeem(shares);
        
        // Withdraw from strategies first if needed
        uint256 vaultBalance = IERC20(asset()).balanceOf(address(this));
        if (assets > vaultBalance) {
            _withdrawFromStrategies(assets - vaultBalance);
        }

        assets = super.redeem(shares, receiver, owner);
    }

    function totalAssets() public view override returns (uint256) {
        uint256 vaultBalance = IERC20(asset()).balanceOf(address(this));
        uint256 investedValue = 0;
        
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i].active) {
                investedValue += strategies[i].adapter.totalValue();
            }
        }
        
        return vaultBalance + investedValue;
    }

    // ============ Strategy Management ============

    function addStrategy(address strategyAdapter, uint256 allocationBps) 
        external 
        onlyRole(STRATEGY_MANAGER_ROLE) 
    {
        if (allocationBps == 0 || allocationBps > BASIS_POINTS) revert InvalidAllocation();
        if (approvedStrategies[strategyAdapter]) revert StrategyAlreadyAdded();
        if (_getTotalAllocation() + allocationBps > BASIS_POINTS) revert TotalAllocationExceeds100Percent();

        strategies.push(Strategy({
            adapter: IYieldStrategy(strategyAdapter),
            allocationBps: allocationBps,
            invested: 0,
            active: true
        }));
        
        approvedStrategies[strategyAdapter] = true;
        
        emit StrategyAdded(strategyAdapter, allocationBps);
    }

    function removeStrategy(uint256 strategyIndex) 
        external 
        onlyRole(STRATEGY_MANAGER_ROLE) 
    {
        if (strategyIndex >= strategies.length) revert StrategyNotFound();
        
        Strategy storage strategy = strategies[strategyIndex];
        address strategyAddr = address(strategy.adapter);
        
        // Withdraw all funds from strategy
        if (strategy.invested > 0) {
            strategy.adapter.withdraw(strategy.invested);
            totalInvested -= strategy.invested;
        }
        
        strategy.active = false;
        approvedStrategies[strategyAddr] = false;
        
        emit StrategyRemoved(strategyAddr);
    }

    function updateStrategyAllocation(uint256 strategyIndex, uint256 newAllocationBps) 
        external 
        onlyRole(STRATEGY_MANAGER_ROLE) 
    {
        if (strategyIndex >= strategies.length) revert StrategyNotFound();
        if (newAllocationBps == 0 || newAllocationBps > BASIS_POINTS) revert InvalidAllocation();
        
        Strategy storage strategy = strategies[strategyIndex];
        uint256 oldAllocation = strategy.allocationBps;
        
        uint256 totalAllocation = _getTotalAllocation() - oldAllocation + newAllocationBps;
        if (totalAllocation > BASIS_POINTS) revert TotalAllocationExceeds100Percent();
        
        strategy.allocationBps = newAllocationBps;
        
        emit StrategyAllocationUpdated(address(strategy.adapter), oldAllocation, newAllocationBps);
    }

    // ============ Harvest & Yield Management ============

    function harvest() external onlyRole(HARVESTER_ROLE) returns (uint256 totalHarvested) {
        if (block.timestamp < lastHarvestTimestamp + HARVEST_INTERVAL) {
            revert HarvestTooFrequent();
        }
        
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i].active) {
                uint256 harvested = strategies[i].adapter.harvest();
                totalHarvested += harvested;
            }
        }
        
        lastHarvestTimestamp = block.timestamp;
        
        emit Harvested(totalHarvested, convertToAssets(1e18));
    }

    function rebalance() external onlyRole(STRATEGY_MANAGER_ROLE) {
        uint256 total = totalAssets();
        
        for (uint256 i = 0; i < strategies.length; i++) {
            if (!strategies[i].active) continue;
            
            uint256 target = (total * strategies[i].allocationBps) / BASIS_POINTS;
            
            if (strategies[i].invested < target) {
                // Need to deposit more
                uint256 toDeposit = target - strategies[i].invested;
                uint256 vaultBalance = IERC20(asset()).balanceOf(address(this));
                toDeposit = toDeposit > vaultBalance ? vaultBalance : toDeposit;
                
                if (toDeposit > 0) {
                    IERC20(asset()).approve(address(strategies[i].adapter), toDeposit);
                    strategies[i].adapter.deposit(toDeposit);
                    strategies[i].invested += toDeposit;
                    totalInvested += toDeposit;
                    emit DepositedToStrategy(address(strategies[i].adapter), toDeposit);
                }
            } else if (strategies[i].invested > target) {
                // Need to withdraw
                uint256 toWithdraw = strategies[i].invested - target;
                strategies[i].adapter.withdraw(toWithdraw);
                strategies[i].invested -= toWithdraw;
                totalInvested -= toWithdraw;
                emit WithdrawnFromStrategy(address(strategies[i].adapter), toWithdraw);
            }
        }
    }

    // ============ Internal Functions ============

    function _deployToStrategies(uint256 amount) internal {
        if (strategies.length == 0) return;
        
        uint256 remaining = amount;
        
        for (uint256 i = 0; i < strategies.length && remaining > 0; i++) {
            if (!strategies[i].active) continue;
            
            uint256 deployAmount = (amount * strategies[i].allocationBps) / BASIS_POINTS;
            if (deployAmount > remaining) deployAmount = remaining;
            
            if (deployAmount > 0) {
                IERC20(asset()).approve(address(strategies[i].adapter), deployAmount);
                strategies[i].adapter.deposit(deployAmount);
                strategies[i].invested += deployAmount;
                totalInvested += deployAmount;
                remaining -= deployAmount;
                emit DepositedToStrategy(address(strategies[i].adapter), deployAmount);
            }
        }
    }

    function _withdrawFromStrategies(uint256 amountNeeded) internal {
        if (strategies.length == 0 || amountNeeded == 0) return;
        
        uint256 remaining = amountNeeded;
        
        // Pro-rata withdrawal from strategies
        for (uint256 i = 0; i < strategies.length && remaining > 0; i++) {
            if (!strategies[i].active || strategies[i].invested == 0) continue;
            
            uint256 withdrawAmount = remaining;
            if (withdrawAmount > strategies[i].invested) {
                withdrawAmount = strategies[i].invested;
            }
            
            strategies[i].adapter.withdraw(withdrawAmount);
            strategies[i].invested -= withdrawAmount;
            totalInvested -= withdrawAmount;
            remaining -= withdrawAmount;
            emit WithdrawnFromStrategy(address(strategies[i].adapter), withdrawAmount);
        }
    }

    function _getTotalAllocation() internal view returns (uint256) {
        uint256 total = 0;
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i].active) {
                total += strategies[i].allocationBps;
            }
        }
        return total;
    }

    // ============ Admin Functions ============

    function setDepositCap(uint256 newCap) external onlyRole(PARAM_SETTER_ROLE) {
        uint256 oldCap = depositCap;
        depositCap = newCap;
        emit DepositCapUpdated(oldCap, newCap);
    }

    function setMinDeposit(uint256 newMin) external onlyRole(PARAM_SETTER_ROLE) {
        uint256 oldMin = minDeposit;
        minDeposit = newMin;
        emit MinDepositUpdated(oldMin, newMin);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    // ============ View Functions ============

    function getStrategyCount() external view returns (uint256) {
        return strategies.length;
    }

    function getStrategy(uint256 index) external view returns (
        address adapter,
        uint256 allocationBps,
        uint256 invested,
        bool active
    ) {
        if (index >= strategies.length) revert StrategyNotFound();
        Strategy storage s = strategies[index];
        return (address(s.adapter), s.allocationBps, s.invested, s.active);
    }

    function getEstimatedAPY() external view returns (uint256 weightedAPY) {
        uint256 totalAllocation = _getTotalAllocation();
        if (totalAllocation == 0) return 0;
        
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i].active) {
                weightedAPY += (strategies[i].adapter.estimatedAPY() * strategies[i].allocationBps) / BASIS_POINTS;
            }
        }
    }

    function getStrategyValues() external view returns (uint256[] memory values) {
        values = new uint256[](strategies.length);
        for (uint256 i = 0; i < strategies.length; i++) {
            if (strategies[i].active) {
                values[i] = strategies[i].adapter.totalValue();
            }
        }
    }
}
