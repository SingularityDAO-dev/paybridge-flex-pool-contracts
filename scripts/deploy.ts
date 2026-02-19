import { ethers } from "hardhat";
import * as fs from "fs";
import * as path from "path";

async function main() {
  const [deployer] = await ethers.getSigners();
  console.log("Deploying FLEX Pool contracts with account:", deployer.address);

  // Deploy mock USDC for testing
  const MockERC20 = await ethers.getContractFactory("MockERC20");
  const usdc = await MockERC20.deploy("USD Coin", "USDC", 6);
  await usdc.waitForDeployment();
  console.log("MockUSDC deployed to:", await usdc.getAddress());

  // Deploy factory
  const FlexVaultFactory = await ethers.getContractFactory("FlexVaultFactory");
  const factory = await FlexVaultFactory.deploy();
  await factory.waitForDeployment();
  console.log("FlexVaultFactory deployed to:", await factory.getAddress());

  // Create vault
  const tx = await factory.createVault(
    await usdc.getAddress(),
    "Paybridge FLEX Pool",
    "pbFLEX",
    ethers.parseUnits("1000000", 6),
    ethers.parseUnits("100", 6),
    deployer.address
  );

  const receipt = await tx.wait();
  const event = receipt?.logs.find((log: any) => log.fragment?.name === "VaultCreated");
  const vaultAddress = event?.args?.vault;
  
  console.log("FlexVault deployed to:", vaultAddress);

  // Save deployment info
  const deploymentInfo = {
    network: (await ethers.provider.getNetwork()).name,
    chainId: (await ethers.provider.getNetwork()).chainId.toString(),
    timestamp: new Date().toISOString(),
    deployer: deployer.address,
    contracts: {
      mockUSDC: await usdc.getAddress(),
      factory: await factory.getAddress(),
      vault: vaultAddress,
    },
  };

  const deploymentsDir = path.join(__dirname, "..", "deployments");
  if (!fs.existsSync(deploymentsDir)) {
    fs.mkdirSync(deploymentsDir);
  }

  const filename = `deployment-${deploymentInfo.network}-${Date.now()}.json`;
  fs.writeFileSync(
    path.join(deploymentsDir, filename),
    JSON.stringify(deploymentInfo, null, 2)
  );

  console.log("\nDeployment info saved to:", filename);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
