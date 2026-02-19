# FLEX Pool - Liquid Yield Vault

ERC-4626 compliant vault with liquid deposits and DeFi strategy integrations.

## Architecture

- **FlexVault**: Main ERC-4626 vault with share-based accounting
- **StrategyRouter**: Routes funds to approved DeFi strategies
- **YieldAdapter**: Interface for DeFi protocol integrations
- **FlexVaultFactory**: Deploy new vault configurations

## Quick Start

```bash
npm install
npx hardhat compile
npx hardhat test
```
