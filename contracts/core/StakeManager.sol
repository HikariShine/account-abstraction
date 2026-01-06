// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.28;

import "../interfaces/IStakeManager.sol";

/* solhint-disable avoid-low-level-calls */
/* solhint-disable not-rely-on-time */

/**
 * Manage deposits and stakes.
 * Deposit is just a balance used to pay for UserOperations (either by a paymaster or an account).
 * Stake is value locked for at least "unstakeDelay" by a paymaster.
 */
abstract contract StakeManager is IStakeManager {
    /// maps paymaster to their deposits and stakes
    mapping(address => DepositInfo) private deposits;

    /// @inheritdoc IStakeManager
    function getDepositInfo(
        address account
    ) external virtual view returns (DepositInfo memory info) {
        return deposits[account];
    }

    /**
     * Internal method to return just the stake info.
     * @param addr - The account to query.
     */
    function _getStakeInfo(
        address addr
    ) internal virtual view returns (StakeInfo memory info) {
        DepositInfo storage depositInfo = deposits[addr];
        info.stake = depositInfo.stake;
        info.unstakeDelaySec = depositInfo.unstakeDelaySec;
    }

    /// @inheritdoc IStakeManager
    function balanceOf(address account) public virtual view returns (uint256) {
        return deposits[account].deposit;
    }

    receive() external payable {
        depositTo(msg.sender);
    }

    /**
     * Increments an account's deposit.
     * @param account - The account to increment.
     * @param amount  - The amount to increment by.
     * @return the updated deposit of this account
     */
    function _incrementDeposit(address account, uint256 amount) internal virtual returns (uint256) {
        unchecked {
            DepositInfo storage info = deposits[account];
            uint256 newAmount = info.deposit + amount;
            info.deposit = newAmount;
            return newAmount;
        }
    }

    /**
     * Try to decrement the account's deposit.
     * @param account - The account to decrement.
     * @param amount  - The amount to decrement by.
     * @return true if the decrement succeeded (that is, previous balance was at least that amount)
     */
    function _tryDecrementDeposit(address account, uint256 amount) internal virtual returns (bool) {
        unchecked {
            DepositInfo storage info = deposits[account];
            uint256 currentDeposit = info.deposit;
            if (currentDeposit < amount) {
                return false;
            }
            info.deposit = currentDeposit - amount;
            return true;
        }
    }

    /// @inheritdoc IStakeManager
    function depositTo(address account) public virtual payable {
        uint256 newDeposit = _incrementDeposit(account, msg.value);
        emit Deposited(account, newDeposit);
    }

    /// @inheritdoc IStakeManager
    // 该方法用于直接添加质押eth,一个账户在合约内所有钱等于deposit加stake。但stake是锁定的，这个方法等于直接把msg.value添加到stake中，并增加unstakeDelaySec
    function addStake(uint32 unstakeDelaySec) external virtual payable {
        DepositInfo storage info = deposits[msg.sender];
        require(unstakeDelaySec > 0, InvalidUnstakeDelay(unstakeDelaySec, info.unstakeDelaySec));
        require(
            unstakeDelaySec >= info.unstakeDelaySec,
            InvalidUnstakeDelay(unstakeDelaySec, info.unstakeDelaySec)
        );
        uint256 stake = info.stake + msg.value;
        require(stake > 0, InvalidStake(msg.value, info.stake));
        require(stake <= type(uint112).max, InvalidStake(msg.value, info.stake));
        deposits[msg.sender] = DepositInfo(
            info.deposit,
            true,
            uint112(stake),
            unstakeDelaySec,
            0
        );
        emit StakeLocked(msg.sender, stake, unstakeDelaySec);
    }

    /// @inheritdoc IStakeManager
    // 解锁质押，这里修改质押标志，同时修改可以提取的时间
    function unlockStake() external virtual {
        DepositInfo storage info = deposits[msg.sender];
        require(info.unstakeDelaySec != 0, NotStaked(info.stake, info.unstakeDelaySec, info.staked));
        require(info.staked, NotStaked(info.stake, info.unstakeDelaySec, info.staked));
        uint48 withdrawTime = uint48(block.timestamp) + info.unstakeDelaySec;
        info.withdrawTime = withdrawTime;
        info.staked = false;
        emit StakeUnlocked(msg.sender, withdrawTime);
    }

    /// @inheritdoc IStakeManager
    // 这里提取质押，withdrawAddress是提取到的地址，msg.sender决定自己的质押提取到谁的账户
    function withdrawStake(address payable withdrawAddress) external virtual {
        DepositInfo storage info = deposits[msg.sender];
        uint256 stake = info.stake;
        require(stake > 0, NotStaked(info.stake, info.unstakeDelaySec, info.staked));
        require(info.withdrawTime > 0, StakeNotUnlocked(info.withdrawTime, block.timestamp));
        require(
            info.withdrawTime <= block.timestamp,
            WithdrawalNotDue(info.withdrawTime, block.timestamp)
        );
        info.unstakeDelaySec = 0;
        info.withdrawTime = 0;
        info.stake = 0;
        emit StakeWithdrawn(msg.sender, withdrawAddress, stake);
        (bool success, bytes memory ret) = withdrawAddress.call{value: stake}("");
        require(success, StakeWithdrawalFailed(msg.sender, withdrawAddress, stake, ret));
    }

    /// @inheritdoc IStakeManager
    // 直接提取钱包里的钱到某个账户
    function withdrawTo(
        address payable withdrawAddress,
        uint256 withdrawAmount
    ) external virtual {
        DepositInfo storage info = deposits[msg.sender];
        uint256 currentDeposit = info.deposit;
        require(withdrawAmount <= currentDeposit, InsufficientDeposit(currentDeposit, withdrawAmount));
        info.deposit = currentDeposit - withdrawAmount;
        emit Withdrawn(msg.sender, withdrawAddress, withdrawAmount);
        (bool success, bytes memory ret) = withdrawAddress.call{value: withdrawAmount}("");
        require(success, DepositWithdrawalFailed(msg.sender, withdrawAddress, withdrawAmount, ret));
    }
}
