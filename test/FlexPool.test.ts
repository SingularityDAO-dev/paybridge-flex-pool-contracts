import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";
import {
  FlexVault,
  FlexVaultFactory,
  MockYieldStrategy,
  MockERC20,
} from "../typechain-types";

describe("FLEX Pool", function () {
  let vault: FlexVault;
  let factory: FlexVaultFactory;
  let strategy1: MockYieldStrategy;
  let strategy2: MockYieldStrategy;
  let mockUSDC: MockERC20;

  let owner: any, user1: any, user2: any, user3: any;

  beforeEach(async function () {
    [owner, user1, user2, user3] = await ethers.getSigners();

    // Deploy mock USDC
    const MockERC20 = await ethers.getContractFactory("MockERC20");
    mockUSDC = await MockERC20.deploy("USD Coin", "USDC", 6);
    await mockUSDC.waitForDeployment();

    // Mint tokens to users
    const mintAmount = ethers.parseUnits("100000", 6);
    await mockUSDC.mint(user1.address, mintAmount);
    await mockUSDC.mint(user2.address, mintAmount);
    await mockUSDC.mint(user3.address, mintAmount);

    // Deploy factory
    const FlexVaultFactory = await ethers.getContractFactory("FlexVaultFactory");
    factory = await FlexVaultFactory.deploy();
    await factory.waitForDeployment();

    // Create vault
    const tx = await factory.createVault(
      await mockUSDC.getAddress(),
      "Paybridge FLEX Pool",
      "pbFLEX",
      ethers.parseUnits("1000000", 6),
      ethers.parseUnits("100", 6),
      owner.address
    );

    const receipt = await tx.wait();
    const event = receipt?.logs.find((log: any) => log.fragment?.name === "VaultCreated");
    vault = await ethers.getContractAt("FlexVault", event?.args?.vault);

    // Deploy mock strategies
    const MockYieldStrategy = await ethers.getContractFactory("MockYieldStrategy");
    strategy1 = await MockYieldStrategy.deploy(
      await mockUSDC.getAddress(),
      await vault.getAddress(),
      500 // 5% APY
    );
    await strategy1.waitForDeployment();

    strategy2 = await MockYieldStrategy.deploy(
      await mockUSDC.getAddress(),
      await vault.getAddress(),
      800 // 8% APY
    );
    await strategy2.waitForDeployment();

    // Approve tokens
    const largeApproval = ethers.parseUnits("10000000", 6);
    await mockUSDC.connect(user1).approve(await vault.getAddress(), largeApproval);
    await mockUSDC.connect(user2).approve(await vault.getAddress(), largeApproval);
    await mockUSDC.connect(user3).approve(await vault.getAddress(), largeApproval);
  });

  describe("Deployment", function () {
    it("Should set correct parameters", async function () {
      expect(await vault.asset()).to.equal(await mockUSDC.getAddress());
      expect(await vault.name()).to.equal("Paybridge FLEX Pool");
      expect(await vault.symbol()).to.equal("pbFLEX");
      expect(await vault.depositCap()).to.equal(ethers.parseUnits("1000000", 6));
      expect(await vault.minDeposit()).to.equal(ethers.parseUnits("100", 6));
    });

    it("Should have correct initial state", async function () {
      expect(await vault.totalAssets()).to.equal(0);
      expect(await vault.totalSupply()).to.equal(0);
      expect(await vault.getStrategyCount()).to.equal(0);
    });
  });

  describe("Deposits", function () {
    it("Should accept deposits and mint shares", async function () {
      const depositAmount = ethers.parseUnits("1000", 6);
      
      await expect(vault.connect(user1).deposit(depositAmount, user1.address))
        .to.emit(vault, "Deposit")
        .withArgs(user1.address, user1.address, depositAmount, await vault.previewDeposit(depositAmount));

      expect(await vault.totalAssets()).to.equal(depositAmount);
      expect(await vault.balanceOf(user1.address)).to.be.gt(0);
    });

    it("Should calculate shares correctly", async function () {
      // First deposit: 1:1 ratio
      await vault.connect(user1).deposit(ethers.parseUnits("1000", 6), user1.address);
      const shares1 = await vault.balanceOf(user1.address);
      expect(shares1).to.equal(ethers.parseUnits("1000", 6));

      // Add yield to increase share price
      await strategy1.simulateYield(ethers.parseUnits("100", 6));

      // Second deposit should get fewer shares
      await vault.connect(user2).deposit(ethers.parseUnits("1000", 6), user2.address);
      const shares2 = await vault.balanceOf(user2.address);
      expect(shares2).to.be.lt(shares1);
    });

    it("Should reject deposits below minimum", async function () {
      await expect(vault.connect(user1).deposit(ethers.parseUnits("50", 6), user1.address))
        .to.be.revertedWithCustomError(vault, "BelowMinimumDeposit");
    });

    it("Should reject deposits above cap", async function () {
      await expect(vault.connect(user1).deposit(ethers.parseUnits("2000000", 6), user1.address))
        .to.be.revertedWithCustomError(vault, "DepositCapExceeded");
    });

    it("Should accept mint with shares", async function () {
      const shares = ethers.parseUnits("1000", 6);
      const assets = await vault.previewMint(shares);
      
      await vault.connect(user1).mint(shares, user1.address);
      
      expect(await vault.balanceOf(user1.address)).to.equal(shares);
      expect(await vault.totalAssets()).to.equal(assets);
    });
  });

  describe("Strategy Management", function () {
    it("Should add strategies", async function () {
      await vault.addStrategy(await strategy1.getAddress(), 5000); // 50%
      
      expect(await vault.getStrategyCount()).to.equal(1);
      expect(await vault.approvedStrategies(await strategy1.getAddress())).to.be.true;
    });

    it("Should auto-deploy to strategies on deposit", async function () {
      await vault.addStrategy(await strategy1.getAddress(), 10000); // 100%
      
      const depositAmount = ethers.parseUnits("1000", 6);
      await vault.connect(user1).deposit(depositAmount, user1.address);
      
      const strategy = await vault.getStrategy(0);
      expect(strategy.invested).to.equal(depositAmount);
    });

    it("Should remove strategies", async function () {
      await vault.addStrategy(await strategy1.getAddress(), 5000);
      
      await vault.removeStrategy(0);
      
      const strategy = await vault.getStrategy(0);
      expect(strategy.active).to.be.false;
    });

    it("Should update strategy allocations", async function () {
      await vault.addStrategy(await strategy1.getAddress(), 5000);
      
      await vault.updateStrategyAllocation(0, 7500);
      
      const strategy = await vault.getStrategy(0);
      expect(strategy.allocationBps).to.equal(7500);
    });

    it("Should reject allocations over 100%", async function () {
      await vault.addStrategy(await strategy1.getAddress(), 6000);
      await expect(vault.addStrategy(await strategy2.getAddress(), 5000))
        .to.be.revertedWithCustomError(vault, "TotalAllocationExceeds100Percent");
    });
  });

  describe("Withdrawals", function () {
    beforeEach(async function () {
      await vault.addStrategy(await strategy1.getAddress(), 10000);
      await vault.connect(user1).deposit(ethers.parseUnits("1000", 6), user1.address);
    });

    it("Should allow withdrawals", async function () {
      const withdrawAmount = ethers.parseUnits("500", 6);
      const balanceBefore = await mockUSDC.balanceOf(user1.address);
      
      await vault.connect(user1).withdraw(withdrawAmount, user1.address, user1.address);
      
      const balanceAfter = await mockUSDC.balanceOf(user1.address);
      expect(balanceAfter - balanceBefore).to.equal(withdrawAmount);
    });

    it("Should redeem shares", async function () {
      const shares = await vault.balanceOf(user1.address);
      const balanceBefore = await mockUSDC.balanceOf(user1.address);
      
      await vault.connect(user1).redeem(shares, user1.address, user1.address);
      
      const balanceAfter = await mockUSDC.balanceOf(user1.address);
      expect(balanceAfter).to.be.gt(balanceBefore);
      expect(await vault.balanceOf(user1.address)).to.equal(0);
    });

    it("Should withdraw from strategies if needed", async function () {
      // First deposit goes to strategy
      const depositAmount = ethers.parseUnits("1000", 6);
      
      // Now withdraw - should pull from strategy
      const withdrawAmount = ethers.parseUnits("500", 6);
      await vault.connect(user1).withdraw(withdrawAmount, user1.address, user1.address);
      
      const strategy = await vault.getStrategy(0);
      expect(strategy.invested).to.equal(depositAmount - withdrawAmount);
    });
  });

  describe("Harvest", function () {
    beforeEach(async function () {
      await vault.addStrategy(await strategy1.getAddress(), 10000);
      await vault.connect(user1).deposit(ethers.parseUnits("1000", 6), user1.address);
    });

    it("Should harvest yield", async function () {
      // Simulate yield
      await strategy1.simulateYield(ethers.parseUnits("50", 6));
      
      // Fast forward past harvest interval
      await time.increase(86401);
      
      await expect(vault.harvest())
        .to.emit(vault, "Harvested");
    });

    it("Should reject harvest too frequently", async function () {
      await vault.harvest();
      
      await expect(vault.harvest())
        .to.be.revertedWithCustomError(vault, "HarvestTooFrequent");
    });

    it("Should increase share price after harvest", async function () {
      const priceBefore = await vault.convertToAssets(ethers.parseUnits("1", 6));
      
      await strategy1.simulateYield(ethers.parseUnits("100", 6));
      await time.increase(86401);
      await vault.harvest();
      
      const priceAfter = await vault.convertToAssets(ethers.parseUnits("1", 6));
      expect(priceAfter).to.be.gt(priceBefore);
    });
  });

  describe("View Functions", function () {
    it("Should return correct maxDeposit", async function () {
      const max = await vault.maxDeposit(user1.address);
      expect(max).to.equal(ethers.parseUnits("1000000", 6));
    });

    it("Should return correct preview values", async function () {
      const assets = ethers.parseUnits("1000", 6);
      const shares = await vault.previewDeposit(assets);
      
      expect(await vault.previewMint(shares)).to.equal(assets);
    });
  });

  describe("Admin Functions", function () {
    it("Should pause and unpause", async function () {
      await vault.pause();
      
      await expect(vault.connect(user1).deposit(ethers.parseUnits("1000", 6), user1.address))
        .to.be.revertedWithCustomError(vault, "EnforcedPause");
      
      await vault.unpause();
      
      await expect(vault.connect(user1).deposit(ethers.parseUnits("1000", 6), user1.address))
        .to.emit(vault, "Deposit");
    });

    it("Should update deposit cap", async function () {
      await vault.setDepositCap(ethers.parseUnits("2000000", 6));
      expect(await vault.depositCap()).to.equal(ethers.parseUnits("2000000", 6));
    });

    it("Should reject unauthorized admin actions", async function () {
      await expect(vault.connect(user1).setDepositCap(ethers.parseUnits("2000000", 6)))
        .to.be.revertedWithCustomError(vault, "AccessControlUnauthorizedAccount");
    });
  });

  describe("Factory", function () {
    it("Should track created vaults", async function () {
      expect(await factory.getVaultCount()).to.equal(1);
      
      await factory.createVault(
        await mockUSDC.getAddress(),
        "FLEX Pool 2",
        "pbFLEX2",
        ethers.parseUnits("500000", 6),
        ethers.parseUnits("50", 6),
        owner.address
      );
      
      expect(await factory.getVaultCount()).to.equal(2);
    });

    it("Should mark vaults as valid", async function () {
      expect(await factory.isVault(await vault.getAddress())).to.be.true;
    });
  });
});
