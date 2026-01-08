// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.28;

/* solhint-disable avoid-low-level-calls */
/* solhint-disable gas-calldata-parameters */
/* solhint-disable no-inline-assembly */

import "../interfaces/IAccount.sol";
import "../interfaces/IAccountExecute.sol";
import "../interfaces/IEntryPoint.sol";
import "../interfaces/IPaymaster.sol";

import "./UserOperationLib.sol";
import "./StakeManager.sol";
import "./NonceManager.sol";
import "./Helpers.sol";
import "./SenderCreator.sol";
import "./Eip7702Support.sol";
import "../utils/Exec.sol";

import "@openzeppelin/contracts/utils/introspection/ERC165.sol";
import "@openzeppelin/contracts/utils/cryptography/EIP712.sol";

/**
 * Always verify the EntryPoint addresses across multiple trusted sources.
 * Visit https://docs.erc4337.io/ for instructions and official documentation.
 * Account-Abstraction (EIP-4337) singleton EntryPoint v0.9 implementation.
 * Only one instance required on each chain.
 * @custom:security-contact https://bounty.ethereum.org
 */
contract EntryPoint is IEntryPoint, StakeManager, NonceManager, ERC165, EIP712 {

    using UserOperationLib for PackedUserOperation;
    using Eip7702Support for address;

    /**
     * internal-use constants
     */

    // allow some slack for future gas price changes.
    uint256 private constant INNER_GAS_OVERHEAD = 10000;

    // Marker for inner call revert on out of gas
    bytes32 private constant INNER_OUT_OF_GAS = hex"deaddead";
    bytes32 private constant INNER_REVERT_LOW_PREFUND = hex"deadaa51";

    uint256 private constant REVERT_REASON_MAX_LEN = 2048;
    // Penalty charged for either unused execution gas or postOp gas
    uint256 private constant UNUSED_GAS_PENALTY_PERCENT = 10;
    // Threshold below which no penalty would be charged
    uint256 private constant PENALTY_GAS_THRESHOLD = 40000;

    uint48 private constant VALIDITY_BLOCK_RANGE_FLAG = 0x800000000000;
    uint48 private constant VALIDITY_BLOCK_RANGE_MASK = 0x7fffffffffff;

    SenderCreator private immutable _senderCreator = new SenderCreator();

    string constant internal DOMAIN_NAME = "ERC4337";
    string constant internal DOMAIN_VERSION = "1";

    bytes32 transient private currentUserOpHash;

    error Reentrancy();

    constructor() EIP712(DOMAIN_NAME, DOMAIN_VERSION)  {
    }

    modifier nonReentrant() { // 这个导致msg.sender不能是带代理的eoa账户，否则会有问题。
        require(
            // solhint-disable avoid-tx-origin
            tx.origin == msg.sender && msg.sender.code.length == 0,
            Reentrancy()
        );
        _;
    }

    /// @inheritdoc IEntryPoint
    // 主要入口方法，一般由bundler调用，进行验证和执行。
    function handleOps(
        PackedUserOperation[] calldata ops,
        address payable beneficiary
    ) external virtual nonReentrant {
        uint256 opslen = ops.length;
        UserOpInfo[] memory opInfos = new UserOpInfo[](opslen);
        unchecked {
            _iterateValidationPhase(ops, opInfos, address(0), 0);

            uint256 collected = 0;
            emit BeforeExecution();
            // 每次执行collected增加，这个预期是每次执行消耗的gasfee
            for (uint256 i = 0; i < opslen; i++) {
                collected += _executeUserOp(i, ops[i], opInfos[i]);
            }
            // 最后补偿结果，其实就是给beneficiary奖励
            _compensate(beneficiary, collected);
        }
    }

    /// @inheritdoc IEntryPoint
    /**
     * 多个聚合操作，opsPerAggregator是个数组，每个opsPerAggregator包含一个PackedUserOperation数组
     * Aggregator（也叫 Aggregator contract 或 Authorizer）是一个可选的智能合约实体，它允许多个 UserOperation 共享同一个签名验证过程，而不是每个 UserOp 单独验证签名。
     * 其实现原理也很简单，验签在签，后面userOp的验签方法，调用SimpleAccount时，该合约返回数据里的前20个字节设置为aggregator地址即可，表示account认可这个aggregator的验签逻辑
     * 正常情况下（无 aggregator）：每个 UserOp 的签名由其 sender（account 合约）的 validateUserOp 函数单独验证 → 签名数据重复上链 → calldata 成本高，尤其是批量操作时。
     * 使用 aggregator：多个 UserOp 可以用同一个聚合签名（aggregated signature）来一次性验证 → 节省 calldata gas，提高批量效率和 scalability。
     * 这特别适用于：
     * BLS 签名（Boneh–Lynn–Shacham）等支持原生聚合的方案（一个聚合签名验证多个独立消息）。
     * 其他自定义聚合逻辑（比如多签、session key 聚合、设备绑定签名等）。
     * Rollup / L2 场景：减少 calldata 开销（因为 L2 经常把数据 post 到 L1）。
     */
    function handleAggregatedOps(
        UserOpsPerAggregator[] calldata opsPerAggregator,
        address payable beneficiary
    ) external virtual nonReentrant {

        unchecked {
            uint256 opasLen = opsPerAggregator.length;
            uint256 totalOps = 0;
            for (uint256 i = 0; i < opasLen; i++) {
                UserOpsPerAggregator calldata opa = opsPerAggregator[i];
                PackedUserOperation[] calldata ops = opa.userOps;
                IAggregator aggregator = opa.aggregator;

                // address(1) is special marker of "signature error"
                require(
                    address(aggregator) != address(1),
                    SignatureValidationFailed(address(aggregator))
                );

                if (address(aggregator) != address(0)) { // 如果有aggregator，则验证签名
                    // solhint-disable-next-line no-empty-blocks
                    try aggregator.validateSignatures(ops, opa.signature) {} catch {
                        revert SignatureValidationFailed(address(aggregator));
                    }
                }

                totalOps += ops.length;
            }

            UserOpInfo[] memory opInfos = new UserOpInfo[](totalOps);

            // 这个流程和handleUserOp里差不多
            uint256 opIndex = 0;
            for (uint256 a = 0; a < opasLen; a++) {
                UserOpsPerAggregator calldata opa = opsPerAggregator[a];
                PackedUserOperation[] calldata ops = opa.userOps;
                IAggregator aggregator = opa.aggregator;

                opIndex += _iterateValidationPhase(ops, opInfos, address(aggregator), opIndex);
            }

            emit BeforeExecution();

            uint256 collected = 0;
            opIndex = 0;
            // 同上，多了层循环
            for (uint256 a = 0; a < opasLen; a++) {
                UserOpsPerAggregator calldata opa = opsPerAggregator[a];
                emit SignatureAggregatorChanged(address(opa.aggregator));
                PackedUserOperation[] calldata ops = opa.userOps;
                uint256 opslen = ops.length;

                for (uint256 i = 0; i < opslen; i++) {
                    collected += _executeUserOp(opIndex, ops[i], opInfos[opIndex]);
                    opIndex++;
                }
            }

            _compensate(beneficiary, collected);
        }
    }

    /// @inheritdoc IEntryPoint
    // 计算userOp的hash，同签名逻辑。
    function getUserOpHash(
        PackedUserOperation calldata userOp
    ) public view returns (bytes32) {
        // 正常没有7702时，这里overrideInitCodeHash返回0，使用userOp中的initCode的hash。如果
        // 如果initCode以0x7702开始，则表示user是一个EIP7702账户，使用自己的账户作为合约Account即可。
        // 同时返回codeHash逻辑为：initCode长度小于20返回代理地址的hash，大于20返回(代理地址加上initCode从20到最后的字节)的hash。
        // 这里20字节是要去掉开头的0x7702(会前面补0扩展为20字节)，initCode = 0x7702 || optionalPayload，其实就是把0x7702扩充成20字节当做一个地址使用
        bytes32 overrideInitCodeHash = Eip7702Support._getEip7702InitCodeHashOverride(userOp);
        // userOp.hash方法来自UserOperationLib.sol，这里计算方式是把几个字段abi编码，再计算Keccak256(不定长字段单独计算Keccak256)
        // 这里toTypedDataHash是EIP712规范，0x1901拼接32字节的domainSeparator，再拼接32字节的hash，最后再计算拼好的66字节的hash，即结果
        // 这里override的作用还得等7702看完才知道
        return
            MessageHashUtils.toTypedDataHash(getDomainSeparatorV4(), userOp.hash(overrideInitCodeHash));
    }
    /// @inheritdoc IEntryPoint
    function getCurrentUserOpHash(
    ) public view returns (bytes32) {
        return currentUserOpHash;
    }

    /// @inheritdoc IEntryPoint
    // 获取sender对应的合约钱包地址，SimpleAccount地址
    function getSenderAddress(bytes calldata initCode) external virtual {
        // 调用senderCreator的createSender方法，创建sender合约，返回地址。如果已有合约则直接返回。
        address sender = senderCreator().createSender(initCode);
        revert SenderAddressResult(sender);
    }

    /// @inheritdoc IEntryPoint
    function senderCreator() public view virtual returns (ISenderCreator) {
        return _senderCreator;
    }

    /// @inheritdoc IEntryPoint
    function delegateAndRevert(address target, bytes calldata data) external virtual {
        (bool success, bytes memory ret) = target.delegatecall(data);
        revert DelegateAndRevert(success, ret);
    }

    function getPackedUserOpTypeHash() external virtual pure returns (bytes32) {
        return UserOperationLib.PACKED_USEROP_TYPEHASH;
    }

    function getDomainSeparatorV4() public virtual view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) public view virtual override returns (bool) {
        // note: solidity "type(IEntryPoint).interfaceId" is without inherited methods but we want to check everything
        return interfaceId == (type(IEntryPoint).interfaceId ^ type(IStakeManager).interfaceId ^ type(INonceManager).interfaceId) ||
        interfaceId == type(IEntryPoint).interfaceId ||
        interfaceId == type(IStakeManager).interfaceId ||
        interfaceId == type(INonceManager).interfaceId ||
            super.supportsInterface(interfaceId);
    }

    /**
     * Compensate the caller's beneficiary address with the collected fees of all UserOperations.
     * @param beneficiary - The address to receive the fees.
     * @param amount      - Amount to transfer.
     */
    function _compensate(address payable beneficiary, uint256 amount) internal virtual {
        require(beneficiary != address(0), InvalidBeneficiary(beneficiary));
        // 清理currentUserOpHash
        currentUserOpHash = bytes32(0);
        // 把本次交易的手续费转给beneficiary，一般都是bundler自己
        (bool success, bytes memory ret) = beneficiary.call{value: amount}("");
        require(success, FailedSendToBeneficiary(beneficiary, amount, ret));
    }

    /**
     * Execute a user operation.
     * @param opIndex    - Index into the opInfo array.
     * @param userOp     - The userOp to execute.
     * @param opInfo     - The opInfo filled by validatePrepayment for this userOp.
     * @return collected - The total amount this userOp paid.
     * 前面校验完成，这里执行用户操作
     */
    function _executeUserOp(
        uint256 opIndex,
        PackedUserOperation calldata userOp,
        UserOpInfo memory opInfo
    )
    internal virtual
    returns (uint256 collected) {
        // 记录执行前gas
        uint256 preGas = gasleft();
        // 当前用户操作的opHash，记录在transient中
        currentUserOpHash = opInfo.userOpHash;
        // 取到context
        bytes memory context = _getMemoryBytesFromOffset(opInfo.contextOffset);
        bool success;
        {
            uint256 saveFreePtr = _getFreePtr();
            // 取到实际调用的calldata
            bytes calldata callData = userOp.callData;
            bytes memory innerCall;
            bytes4 methodSig;
            assembly ("memory-safe") {
                let len := callData.length
                if gt(len, 3) { // 长度大于3，则加载四字节的方法签名，这里是加载32字节，再转为取byte4，这就是取前四个字节
                    methodSig := calldataload(callData.offset)
                }
            }
            // 这里是一个特殊逻辑，如果用户请求的calldata以executeUserOp方法selector开头，则执行executeUserOp方法调用
            if (methodSig == IAccountExecute.executeUserOp.selector) {
                // 如果是executeUserOp方法，则传递userOp和userOpHash过去，这个主要看account的视线
                bytes memory executeUserOp = abi.encodeCall(IAccountExecute.executeUserOp, (userOp, opInfo.userOpHash));
                // this.innerHandleOp传入的是一个选择器，这里innerCall方法相当于编码了一个当前合约调用，主要目的是开启一个新的调用上下文(新的内存和栈)
                innerCall = abi.encodeCall(this.innerHandleOp, (executeUserOp, opInfo, context));
            } else
            {   // 同上，但是参数穿的是callData
                innerCall = abi.encodeCall(this.innerHandleOp, (callData, opInfo, context));
            }
            assembly ("memory-safe") {
                // 调用本合约方法
                success := call(gas(), address(), 0, add(innerCall, 0x20), mload(innerCall), 0, 32)
                // 返回结果，这个结果是执行使用到的gasfee
                collected := mload(0)
            }
            // 恢复内存
            _restoreFreePtr(saveFreePtr);
        }
        if (!success) { // 调用未成功，则获取失败原因
            bytes32 innerRevertCode;
            assembly ("memory-safe") {
                let len := returndatasize() // 取返回的长度
                if eq(32, len) { // 如果长度等于32，则这个字节是innerRevertCode
                    returndatacopy(0, 0, 32)
                    innerRevertCode := mload(0)
                }
            }
            if (innerRevertCode == INNER_OUT_OF_GAS) { // 如果是INNER_OUT_OF_GAS
                // handleOps was called with gas limit too low. abort entire bundle.
                // can only be caused by bundler (leaving not enough gas for inner call)
                revert FailedOp(opIndex, "AA95 out of gas");
            } else if (innerRevertCode == INNER_REVERT_LOW_PREFUND) { // 如果是INNER_REVERT_LOW_PREFUND
                // innerCall reverted on prefund too low. treat entire prefund as "gas cost"
                uint256 actualGas = preGas - gasleft() + opInfo.preOpGas; // 当前执行使用的gas加上preOpGas等于实际gas
                uint256 actualGasCost = opInfo.prefund; // prefund为根据五个limit参数计算出来的gasfee价值，非实际使用
                _emitPrefundTooLow(opInfo); // 触发prefund太少
                _emitUserOperationEvent(opInfo, false, actualGasCost, actualGas); // 触发用户操作事件
                collected = actualGasCost; // 返回实际使用的gas，这个感觉主要是给模拟用的，实际调用到这里就失败了
            } else { // 其他情况，从返回数据获取失败原因，一般是字符串原因
                uint256 freePtr = _getFreePtr();
                emit PostOpRevertReason(
                    opInfo.userOpHash,
                    opInfo.mUserOp.sender,
                    opInfo.mUserOp.nonce,
                    Exec.getReturnData(REVERT_REASON_MAX_LEN)
                );
                _restoreFreePtr(freePtr);
                // 实际gas使用
                uint256 actualGas = preGas - gasleft() + opInfo.preOpGas;
                // 执行postExecution，这个post是revert也需要执行的，传入类型，opInfo，上下文和上面的实际gas使用
                // collected是实际使用的gasfee，这里原因固定是postOpReverted
                collected = _postExecution(
                    IPaymaster.PostOpMode.postOpReverted,
                    opInfo,
                    context,
                    actualGas
                );
            }
        }
    }

    /**
     * Emit the UserOperationEvent for the given UserOperation.
     *
     * @param opInfo         - The details of the current UserOperation.
     * @param success        - Whether the execution of the UserOperation has succeeded or not.
     * @param actualGasCost  - The actual cost of the consumed gas charged from the sender or the paymaster.
     * @param actualGas      - The actual amount of gas used.
     */
    function _emitUserOperationEvent(UserOpInfo memory opInfo, bool success, uint256 actualGasCost, uint256 actualGas) internal virtual {
        emit UserOperationEvent(
            opInfo.userOpHash,
            opInfo.mUserOp.sender,
            opInfo.mUserOp.paymaster,
            opInfo.mUserOp.nonce,
            success,
            actualGasCost,
            actualGas
        );
    }

    /**
     * Emit the UserOperationPrefundTooLow event for the given UserOperation.
     *
     * @param opInfo - The details of the current UserOperation.
     */
    function _emitPrefundTooLow(UserOpInfo memory opInfo) internal virtual {
        emit UserOperationPrefundTooLow(
            opInfo.userOpHash,
            opInfo.mUserOp.sender,
            opInfo.mUserOp.nonce
        );
    }

    /**
     * Iterate over calldata PackedUserOperation array and perform account and paymaster validation.
     * @notice UserOpInfo is a global array of all UserOps while PackedUserOperation is grouped per aggregator.
     *
     * @param ops - an array of UserOps to be validated
     * @param opInfos - an array of UserOp metadata being read and filled in during this function's execution
     * @param expectedAggregator - an address of the aggregator specified for a given UserOp if any, or address(0)
     * @param opIndexOffset - an offset for the index between 'ops' and 'opInfos' arrays, see the notice.
     * @return opsLen - processed UserOps (length of "ops" array)
     */
    function _iterateValidationPhase(
        PackedUserOperation[] calldata ops,
        UserOpInfo[] memory opInfos,
        address expectedAggregator,
        uint256 opIndexOffset
    ) internal virtual returns (uint256 opsLen){
        unchecked {
            opsLen = ops.length;
            for (uint256 i = 0; i < opsLen; i++) {
                // 第一步，在执行真实调用前做验证
                UserOpInfo memory opInfo = opInfos[opIndexOffset + i];
                (
                    uint256 validationData,
                    uint256 pmValidationData
                ) = _validatePrepayment(opIndexOffset + i, ops[i], opInfo);
                // 验证账户和paymaster的验证结果，有错误直接revert
                _validateAccountAndPaymasterValidationData(
                    opIndexOffset + i,
                    validationData,
                    pmValidationData,
                    expectedAggregator
                );
            }
        }
    }

    /**
     * A memory copy of UserOp static fields only.
     * Excluding: callData, initCode and signature. Replacing paymasterAndData with paymaster.
     */
    struct MemoryUserOp {
        address sender;
        uint256 nonce;
        uint256 verificationGasLimit;
        uint256 callGasLimit;
        uint256 paymasterVerificationGasLimit;
        uint256 paymasterPostOpGasLimit;
        uint256 preVerificationGas;
        address paymaster;
        uint256 maxFeePerGas;
        uint256 maxPriorityFeePerGas;
    }

    struct UserOpInfo {
        MemoryUserOp mUserOp;
        bytes32 userOpHash;
        uint256 prefund;
        uint256 contextOffset;
        uint256 preOpGas;
    }

    /**
     * Inner function to handle a UserOperation.
     * Must be declared "external" to open a call context, but it can only be called by handleOps.
     * @param callData - The callData to execute.
     * @param opInfo   - The UserOpInfo struct.
     * @param context  - The context bytes.
     * @return actualGasCost - the actual cost in eth this UserOperation paid for gas
     * 这个在_executeUserOp中通过call调用，这里执行了_postExecution。如果这里revert了，则在上一层执行_postExecution
     * 返回实际的gasCost，注意这个gascost是gas*fee
     */
    function innerHandleOp(
        bytes memory callData,
        UserOpInfo memory opInfo,
        bytes calldata context
    ) external virtual returns (uint256 actualGasCost) {
        uint256 preGas = gasleft();
        // 只能被自己call
        require(msg.sender == address(this), InternalFunction());
        MemoryUserOp memory mUserOp = opInfo.mUserOp;
        // 调用时的gasLimit限制
        uint256 callGasLimit = mUserOp.callGasLimit;
        unchecked {
        // handleOps was called with gas limit too low. abort entire bundle.
        // 剩余gas小于调用时的限制，则revert，说明out of gas了
            if (
                gasleft() * 63 / 64 <
                callGasLimit +
                mUserOp.paymasterPostOpGasLimit +
                INNER_GAS_OVERHEAD
            ) {
                assembly ("memory-safe") {
                    mstore(0, INNER_OUT_OF_GAS)
                    revert(0, 32)
                }
            }
        }
        // 先设置为成功
        IPaymaster.PostOpMode mode = IPaymaster.PostOpMode.opSucceeded;
        if (callData.length > 0) { // 如果有calldata，则调用sender，原封不动的传calldata，并限制gaslimit
            // 当是SimpleAccount时，这个calldata以execute和executeBacth开头，调这两个方法之一，如果是IAccountExecute则是executeUserOp方法
            // 所以这里的calldata里面包含的SimpleAccount的方法签名和参数，这个参数里面还是有调其他合约的calldata
            bool success = Exec.call(mUserOp.sender, 0, callData, callGasLimit);
            if (!success) {
                // 调用返回revert，则获取revert reason
                uint256 freePtr = _getFreePtr();
                bytes memory result = Exec.getReturnData(REVERT_REASON_MAX_LEN);
                if (result.length > 0) {
                    emit UserOperationRevertReason(
                        opInfo.userOpHash,
                        mUserOp.sender,
                        mUserOp.nonce,
                        result
                    );
                }
                _restoreFreePtr(freePtr);
                // 设置mode为失败
                mode = IPaymaster.PostOpMode.opReverted;
            }
        }

        unchecked {
            // 执行完成，再计算下实际gas使用
            uint256 actualGas = preGas - gasleft() + opInfo.preOpGas;
            // 执行post方法
            return _postExecution(mode, opInfo, context, actualGas);
        }
    }

    /**
     * Copy general fields from userOp into the memory opInfo structure.
     * @param userOp  - The user operation.
     * @param mUserOp - The memory user operation.
     * 把packed拆分成UserOp，主要是拆分几个字段
     */
    function _copyUserOpToMemory(
        PackedUserOperation calldata userOp,
        MemoryUserOp memory mUserOp
    ) internal virtual pure {
        mUserOp.sender = userOp.sender;
        mUserOp.nonce = userOp.nonce;
        (mUserOp.verificationGasLimit, mUserOp.callGasLimit) = UserOperationLib.unpackUints(userOp.accountGasLimits);
        mUserOp.preVerificationGas = userOp.preVerificationGas;
        (mUserOp.maxPriorityFeePerGas, mUserOp.maxFeePerGas) = UserOperationLib.unpackUints(userOp.gasFees);
        bytes calldata paymasterAndData = userOp.paymasterAndData;
        if (paymasterAndData.length > 0) {
            require(
                paymasterAndData.length >= UserOperationLib.PAYMASTER_DATA_OFFSET,
                InvalidPaymasterData(paymasterAndData.length)
            );
            address paymaster;
            (paymaster, mUserOp.paymasterVerificationGasLimit, mUserOp.paymasterPostOpGasLimit) = UserOperationLib.unpackPaymasterStaticFields(paymasterAndData);
            require(paymaster != address(0), InvalidPaymaster(paymaster));
            mUserOp.paymaster = paymaster;
        }
    }

    /**
     * Get the required prefunded gas fee amount for an operation.
     *
     * @param mUserOp - The user operation in memory.
     * @return requiredPrefund - the required amount.
     */
    function _getRequiredPrefund(
        MemoryUserOp memory mUserOp
    ) internal virtual pure returns (uint256 requiredPrefund) {
        unchecked {
            uint256 requiredGas = mUserOp.verificationGasLimit +
                            mUserOp.callGasLimit +
                            mUserOp.paymasterVerificationGasLimit +
                            mUserOp.paymasterPostOpGasLimit +
                            mUserOp.preVerificationGas;

            requiredPrefund = requiredGas * mUserOp.maxFeePerGas;
        }
    }

    /**
     * Create sender smart contract account if init code is provided.
     * @param opIndex  - The operation index.
     * @param opInfo   - The operation info.
     * @param initCode - The init code for the smart contract account.
     * 如果sender不存在，则创建
     */
    function _createSenderIfNeeded(
        uint256 opIndex,
        UserOpInfo memory opInfo,
        bytes calldata initCode
    ) internal virtual {
        if (initCode.length != 0) { // 传入参数长度为0则不执行任何操作
            address sender = opInfo.mUserOp.sender;
            if (Eip7702Support._isEip7702InitCode(initCode)) { // 如果InitCode是0x7702开头(也可能是二十字节的结尾)，也就是eip7702合约
                if (initCode.length > 20) { // 大于20的情况下，说明有其他的初始化内容，需要进行初始化
                    // Already validated it is an EIP-7702 delegate (and hence, already has code) - see getUserOpHash()
                    // Note: Can be called multiple times as long as an appropriate initCode is supplied
                    senderCreator().initEip7702Sender{
                            gas: opInfo.mUserOp.verificationGasLimit
                        }(sender, initCode[20 :]); // 使用initEip7702Sender方法进行初始化，传入sender地址和代码
                    // 获取代理地址，这个使用的是Eip7702Support.sol里的_getEip7702Delegate方法
                    address delegate = sender._getEip7702Delegate();
                    emit EIP7702AccountInitialized(opInfo.userOpHash, sender, delegate);
                }
                // 7702直接返回
                return;
            }
            // 小于20是错误的，大于等于20才对
            if (initCode.length < 20) {
                revert FailedOp(opIndex, "AA99 initCode too small");
            }
            // 根据initCode拿到工厂地址
            address factory = address(bytes20(initCode[0 : 20]));
            // 如果sender已经有代码了，则直接返回
            if (sender.code.length != 0) {
                // ignoring the initcode for an existing 'sender' contract
                emit IgnoredInitCode(
                    opInfo.userOpHash,
                    sender,
                    factory
                );
                return;
            }
            // 否则创建sender，传入的gas是verificationGasLimit
            address sender1 = senderCreator().createSender{
                    gas: opInfo.mUserOp.verificationGasLimit
                }(initCode);
            if (sender1 == address(0))
                revert FailedOp(opIndex, "AA13 initCode failed or OOG");
            // 要求地址相同
            if (sender1 != sender)
                revert FailedOp(opIndex, "AA14 initCode must return sender");
            if (sender1.code.length == 0)
                revert FailedOp(opIndex, "AA15 initCode must create sender");
            emit AccountDeployed(
                opInfo.userOpHash,
                sender,
                factory,
                opInfo.mUserOp.paymaster
            );
        }
    }

    /**
     * Call account.validateUserOp.
     * Revert (with FailedOp) in case validateUserOp reverts, or account didn't send required prefund.
     * Decrement account's deposit if needed.
     * @param opIndex         - The operation index.
     * @param op              - The user operation.
     * @param opInfo          - The operation info.
     * @param requiredPrefund - The required prefund amount.
     * @return validationData - The account's validationData.
     */
    function _validateAccountPrepayment(
        uint256 opIndex,
        PackedUserOperation calldata op,
        UserOpInfo memory opInfo,
        uint256 requiredPrefund
    )
    internal virtual
    returns (
        uint256 validationData
    )
    {
        unchecked {
            MemoryUserOp memory mUserOp = opInfo.mUserOp;
            address sender = mUserOp.sender;
            // 创建sender，如果sender没有代码的话
            _createSenderIfNeeded(opIndex, opInfo, op.initCode);
            // 取到paymaster
            address paymaster = mUserOp.paymaster;
            uint256 missingAccountFunds = 0;
            if (paymaster == address(0)) { // 如果paymaster是空，则要求用sender支付
                uint256 bal = balanceOf(sender); // 获取sender存入的balance
                // 如果余额大于需要的，则没有missing，否则把missing放入
                missingAccountFunds = bal > requiredPrefund
                    ? 0
                    : requiredPrefund - bal;
            }
            // 执行validateUserOp验证操作
            validationData = _callValidateUserOp(opIndex, op, opInfo, missingAccountFunds);
            // 如果paymaster为0，此时需要把requiredPrefund提前扣减
            if (paymaster == address(0)) {
                // 直接把sender的deposit减少
                if (!_tryDecrementDeposit(sender, requiredPrefund)) {
                    revert FailedOp(opIndex, "AA21 didn't pay prefund");
                }
            }
        }
    }

    /**
     * Make a call to the sender.validateUserOp() function.
     * Handle wrong output size by reverting with a FailedOp error.
     *
     * @param opIndex - index of the UserOperation in the bundle.
     * @param op - the packed UserOperation object.
     * @param opInfo - the in-memory UserOperation information.
     * @param missingAccountFunds - the amount of deposit the account has to make to cover the UserOperation gas.
     */
    function _callValidateUserOp(
        uint256 opIndex,
        PackedUserOperation calldata op,
        UserOpInfo memory opInfo,
        uint256 missingAccountFunds
    )
    internal virtual returns (uint256 validationData) {
        uint256 gasLimit = opInfo.mUserOp.verificationGasLimit;
        address sender = opInfo.mUserOp.sender;
        bool success;
        {
            // 同样的内存指针操作
            uint256 saveFreePtr = _getFreePtr();
            // 执行validateUserOp调用，调用sender的validateUserOp方法，传入参数
            bytes memory callData = abi.encodeCall(IAccount.validateUserOp, (op, opInfo.userOpHash, missingAccountFunds));
            // 在sender的validateUserOp操作中，主要做了三件事：1. 验证签名。2. 验证nonce。3. 使用account余额支付missingAccountFunds到entrypoint
            assembly ("memory-safe"){
                success := call(gasLimit, sender, 0, add(callData, 0x20), mload(callData), 0, 32)
                // 返回validation数据，是sender返回的。返回的包括签名验证结果和时间有效时间范围
                // @return validationData - Signature and time-range of this operation.
                // 前20字节表示结果，0是验证成功，1是签名失败，其他情况是一个aggregator地址
                //  <20-byte> aggregatorOrSigFail - 0 for valid signature, 1 to mark signature failure,
                //  otherwise, an address of an aggregator contract.
                // 再后面6个字节，这个交易最晚验证时间，超过这个时间就不给验证了，视为失败。0表示无期限。
                //  <6-byte> validUntil - Last timestamp this operation is valid at, or 0 for "indefinitely"
                // 再后面6个字节表示什么时候可以验证这个交易，在这之前不验证
                //  <6-byte> validAfter - first timestamp this operation is valid
                // 如果没有时间区域，则不验证，只看签名。一般最好是带时间范围，避免一个交易过晚被执行。
                //  If the account doesn't use time-range, it is enough to return
                //  SIG_VALIDATION_FAILED value (1) for signature failure.
                //  Note that the validation code cannot use block.timestamp (or block.number) directly.
                validationData := mload(0)
                // any return data size other than 32 is considered failure
                if iszero(eq(returndatasize(), 32)) {
                    success := 0
                }
            }
            _restoreFreePtr(saveFreePtr);
        }
        if (!success) { // 如果验证失败
            if (sender.code.length == 0) {
                revert FailedOp(opIndex, "AA20 account not deployed");
            } else {
                revert FailedOpWithRevert(opIndex, "AA23 reverted", Exec.getReturnData(REVERT_REASON_MAX_LEN));
            }
        }
    }

    /**
     * In case the request has a paymaster:
     *  - Validate paymaster has enough deposit.
     *  - Call paymaster.validatePaymasterUserOp.
     *  - Revert with proper FailedOp in case paymaster reverts.
     *  - Decrement paymaster's deposit.
     * @param opIndex                            - The operation index.
     * @param op                                 - The user operation.
     * @param opInfo                             - The operation info.
     * @return context                           - The Paymaster-provided value to be passed to the 'postOp' function later
     * @return validationData                    - The Paymaster's validationData.
     * paymaster是代付手续费的，一般提供dex的网站会给一个paymaster，但是paymaster要支付复用是需要经过网站服务端验证的，只有验证通过才会返回给前端让用户带上paymaster信息
     * 一般paymaster信息中会包含本次交易的信息，避免滥用。同时客户端提交交易到后端给bundler之前，服务端会再次验证数据避免滥用。
     */
    function _validatePaymasterPrepayment(
        uint256 opIndex,
        PackedUserOperation calldata op,
        UserOpInfo memory opInfo
    ) internal virtual returns (bytes memory context, uint256 validationData) {
        unchecked {
            // 保留下当前剩余gas
            uint256 preGas = gasleft();
            MemoryUserOp memory mUserOp = opInfo.mUserOp;
            address paymaster = mUserOp.paymaster;
            // prefund是根据几个limit乘以price计算出来的
            uint256 requiredPreFund = opInfo.prefund;
            // 减少paymaster的deposit
            if (!_tryDecrementDeposit(paymaster, requiredPreFund)) {
                revert FailedOp(opIndex, "AA31 paymaster deposit too low");
            }
            // paymaster验证用的gasLimit
            uint256 pmVerificationGasLimit = mUserOp.paymasterVerificationGasLimit;
            // 调用paymaster的验证userOp操作
            (context, validationData) = _callValidatePaymasterUserOp(opIndex, op, opInfo);
            // 不能超过pmVerificationGasLimit
            if (preGas - gasleft() > pmVerificationGasLimit) {
                revert FailedOp(opIndex, "AA36 over pmVerificationGasLimit");
            }
            // 最后返回Paymaster的验证结果
        }
    }
    // 验证paymaster
    function _callValidatePaymasterUserOp(
        uint256 opIndex,
        PackedUserOperation calldata op,
        UserOpInfo memory opInfo
    ) internal virtual returns (bytes memory context, uint256 validationData)  {
        // 一如既往的内存操作
        uint256 freePtr = _getFreePtr();
        // 生成调用参数。在paymaster的validatePaymasterUserOp方法中，接受参数PackedUserOperation, userOpHash，prefund(最大消费gas金额)
        // 该方法返回一个bytes memory context，用于标记这次验证的context，用于在当前tx的paymaster的postop中执行，这两个要关联起来
        // 和uint256 validationData
        bytes memory validatePaymasterCall = abi.encodeCall(
            IPaymaster.validatePaymasterUserOp,
            (op, opInfo.userOpHash, opInfo.prefund)
        );
        address paymaster = opInfo.mUserOp.paymaster;
        uint256 paymasterVerificationGasLimit = opInfo.mUserOp.paymasterVerificationGasLimit;
        bool success;
        uint256 contextLength;
        uint256 contextOffset;
        uint256 len;
        assembly ("memory-safe") {
            success := call(paymasterVerificationGasLimit, paymaster, 0, add(validatePaymasterCall, 0x20), mload(validatePaymasterCall), 0, 0)
            len := returndatasize()
            // return data from validatePaymasterUserOp is (bytes context, validationData)
            // encoded as:
            // 32 bytes offset of context (always 64)
            // 32 bytes of validationData
            // 32 bytes of context length
            // context data (rounded up, to 32 bytes boundary)
            // so entire buffer size is (at least) 96+content.length.
            //
            // we use freePtr, fetched before calling encodeCall, as return data pointer.
            // this way we reuse that memory without unnecessary memory expansion
            // 返回值也是abi编码的，结构如下：
            // 位置 | 内容 | 说明
            // 0-31  | 64   | context的偏移量（总是64）
            // 32-63 | validationData | 验证数据
            // 64-95 | contextLength | context的长度
            // 96+   | context数据    | 实际的context内容（32字节对齐）
            returndatacopy(freePtr, 0, len)
            validationData := mload(add(freePtr, 32))
            contextOffset := mload(freePtr)
            // 返回context，也就是指向返回值的内存位置，也即bytes在内存中的表示形式
            context := add(freePtr, 64)
            contextLength := mload(context)
        }

        unchecked {
            if (!success) {
                revert FailedOpWithRevert(opIndex, "AA33 reverted", Exec.getReturnData(REVERT_REASON_MAX_LEN));
            }
            // for a given 'contextLength', calculate the only valid 'returndatasize' value
            uint256 expectedReturnDataSize = 96 + ((contextLength + 31) / 32) * 32;
            if (contextOffset != 64 || len != expectedReturnDataSize) {
                revert FailedOpWithRevert(opIndex, "AA35 malformed paymaster data", Exec.getReturnData(REVERT_REASON_MAX_LEN));
            }
        }
        // 前面用了内存，但是并没有移动空闲指针，这里把指针移动了，顺便也相当于清理了别的内存空间
        finalizeAllocation(freePtr, len);
    }

    /**
     * Revert if either account validationData or paymaster validationData is expired.
     * 验证两个验证结果
     * @param opIndex                 - The operation index.
     * @param validationData          - The account validationData.
     * @param paymasterValidationData - The paymaster validationData.
     * @param expectedAggregator      - The expected aggregator.
     */
    function _validateAccountAndPaymasterValidationData(
        uint256 opIndex,
        uint256 validationData,
        uint256 paymasterValidationData,
        address expectedAggregator
    ) internal virtual view {
        // 从account的验证数据里提取aggregator，并验证是否在有效范围内
        (address aggregator, bool outOfValidityRange, bool isBlockRange) = _getValidationData(
            validationData
        );
        // 请求参数里会传入aggregator，这里要验证两者一致，也就是说account自己要知道支持哪个aggregator
        if (expectedAggregator != aggregator) {
            revert FailedOp(opIndex, "AA24 signature error");
        }
        if (outOfValidityRange) { // 时间超限
            if (isBlockRange) {
                revert FailedOp(opIndex, "AA27 outside valid block range");
            }
            revert FailedOp(opIndex, "AA22 expired or not due");
        }
        // pmAggregator is not a real signature aggregator: we don't have logic to handle it as address.
        // Non-zero address means that the paymaster fails due to some signature check (which is ok only during estimation).
        address pmAggregator;
        // 这里paymaster其实没有aggregator，所以下面要求为0
        (pmAggregator, outOfValidityRange, isBlockRange) = _getValidationData(
            paymasterValidationData
        );
        if (pmAggregator != address(0)) {
            revert FailedOp(opIndex, "AA34 signature error");
        }
        // 时间区间判断
        if (outOfValidityRange) {
            if (isBlockRange) {
                revert FailedOp(opIndex, "AA37 paymaster inval block range");
            }
            // solhint-disable-next-line gas-small-strings
            revert FailedOp(opIndex, "AA32 paymaster expired or not due");
        }
    }

    /**
     * Parse validationData into its components.
     * @param validationData - The packed validation data (sigFailed, validAfter, validUntil).
     * @return aggregator the aggregator of the validationData
     * @return outOfValidityRange true if current time is outside the time range of this validationData.
     * @return isBlockRange 表示范围限制是否是block，false表示是时间
     */
    function _getValidationData(
        uint256 validationData
    ) internal virtual view returns (address aggregator, bool outOfValidityRange, bool isBlockRange) {
        // 都是0，直接验证通过
        if (validationData == 0) {
            return (address(0), false, false);
        }
        // 拆分为三部分：ValidationData(aggregator, validAfter, validUntil)
        ValidationData memory data = _parseValidationData(validationData);
        // using top bit of 'validAfter' and 'validUntil' to indicate block-range instead of time-range
        // 这里还有个特殊逻辑，如果64bit的数据，最高bit是1，表示后面内容使用的是block，而不是time
        if (data.validAfter >= VALIDITY_BLOCK_RANGE_FLAG && data.validUntil >= VALIDITY_BLOCK_RANGE_FLAG) {
            uint48 validAfterBlock = data.validAfter & VALIDITY_BLOCK_RANGE_MASK;
            uint48 validUntilBlock = data.validUntil & VALIDITY_BLOCK_RANGE_MASK;
            outOfValidityRange = block.number > validUntilBlock || block.number <= validAfterBlock;
            isBlockRange = true;
        } else {
            // solhint-disable-next-line not-rely-on-time
            outOfValidityRange = block.timestamp > data.validUntil || block.timestamp <= data.validAfter;
            isBlockRange = false;
        }
        aggregator = data.aggregator;
    }

    /**
     * Validate account and paymaster (if defined) and
     * also make sure total validation doesn't exceed verificationGasLimit.
     * This method is called off-chain (simulateValidation()) and on-chain (from handleOps)
     * @param opIndex    - The index of this userOp into the "opInfos" array.
     * @param userOp     - The packed calldata UserOperation structure to validate.
     * @param outOpInfo  - The empty unpacked in-memory UserOperation structure that will be filled in here.
     *
     * @return validationData          - The account's validationData.
     * @return paymasterValidationData - The paymaster's validationData.
     */
    function _validatePrepayment(
        uint256 opIndex,
        PackedUserOperation calldata userOp,
        UserOpInfo memory outOpInfo
    )
    internal virtual
    returns (uint256 validationData, uint256 paymasterValidationData)
    {
        // 先保存现在的gas，一会儿计算剩余的gas
        uint256 preGas = gasleft();
        // 内存引用
        MemoryUserOp memory mUserOp = outOpInfo.mUserOp;
        // 把calldata数据拷贝到内存中
        _copyUserOpToMemory(userOp, mUserOp);

        // 'getUserOpHash' uses temporary memory allocation and all data allocated inside can be reused after it returns
        // 这一步保存内存指针
        uint256 freePtr = _getFreePtr();
        // 计算hash，和ts里规则相同
        outOpInfo.userOpHash = getUserOpHash(userOp);
        // 恢复内存指针，目的是让上一步用的内存空间释放(内存复用会不会有问题)
        _restoreFreePtr(freePtr);

        // Validate all numeric values in userOp are well below 128 bit, so they can safely be added
        // and multiplied without causing overflow.
        // 取到验证阶段的gas limit
        uint256 verificationGasLimit = mUserOp.verificationGasLimit;
        // 取几个gas limit相关的值中的最大值，用或运算
        uint256 maxGasValues = mUserOp.preVerificationGas |
                    verificationGasLimit |
                        mUserOp.callGasLimit |
                        mUserOp.paymasterVerificationGasLimit |
                        mUserOp.paymasterPostOpGasLimit |
                        mUserOp.maxFeePerGas |
                        mUserOp.maxPriorityFeePerGas;
        // 最大值不能超过uint120
        require(maxGasValues <= type(uint120).max, FailedOp(opIndex, "AA94 gas values overflow"));
        // 根据参数计算提前需要的gas费用
        uint256 requiredPreFund = _getRequiredPrefund(mUserOp);
        // 保存一下
        outOpInfo.prefund = requiredPreFund;
        // 验证账户是否足够支付prefund，还会调用sender方法来支付prefund，并进行sender验证
        validationData = _validateAccountPrepayment(
            opIndex,
            userOp,
            outOpInfo,
            requiredPreFund
        );

        require(
            // 这里验证user的nonce。注意在SimpleAccount里也可以添加nonce验证
            // 注意nonce不能跳，同时前192位是key，后面是这个key对应的nonce
            _validateAndUpdateNonce(mUserOp.sender, mUserOp.nonce),
            FailedOp(opIndex, "AA25 invalid account nonce")
        );

        unchecked {
            if (preGas - gasleft() > verificationGasLimit) { // 要求用掉的gas小于verificationGasLimit，否则报错
                revert FailedOp(opIndex, "AA26 over verificationGasLimit");
            }
        }

        bytes memory context;
        // 下面开始验证paymaster，如果有的话
        if (mUserOp.paymaster != address(0)) {
            (context, paymasterValidationData) = _validatePaymasterPrepayment(
                opIndex,
                userOp,
                outOpInfo
            );
        }
        unchecked {
            // 保存内存中的contextOffset，好处是不用整个内存数据传递，优化gas使用
            outOpInfo.contextOffset = _getOffsetOfMemoryBytes(context);
            // preOp的gas占用，是本方法的使用加上预估的preVerificationGas
            outOpInfo.preOpGas = preGas - gasleft() + userOp.preVerificationGas;
        }
    }

    /**
     * Process post-operation, called just after the callData is executed.
     * If a paymaster is defined and its validation returned a non-empty context, its postOp is called.
     * The excess amount is refunded to the account (or paymaster - if it was used in the request).
     * @param mode      - Whether is called from innerHandleOp, or outside (postOpReverted).
     * @param opInfo    - UserOp fields and info collected during validation.
     * @param context   - The context returned in validatePaymasterUserOp.
     * @param actualGas - The gas used so far by this user operation.到目前为止使用的gas
     *
     * @return actualGasCost - the actual cost in eth this UserOperation paid for gas
     * 执行完calldata再执行这个，返回实际gas占用
     */
    function _postExecution(
        IPaymaster.PostOpMode mode,
        UserOpInfo memory opInfo,
        bytes memory context,
        uint256 actualGas
    ) internal virtual returns (uint256 actualGasCost) {
        // 保存当前gas
        uint256 preGas = gasleft();
        unchecked {
            // 退款地址
            address refundAddress;
            MemoryUserOp memory mUserOp = opInfo.mUserOp;
            // 获取gasPrice，按照eip1559后的算法来计算
            uint256 gasPrice = _getUserOpGasPrice(mUserOp);
            // 取到paymaster
            address paymaster = mUserOp.paymaster;
            // Calculating a penalty for unused execution gas
            {
                // 计算前面执行花了多少gas，actualGas = preGas - gasleft() + opInfo.preOpGas
                uint256 executionGasUsed = actualGas - opInfo.preOpGas;
                // this check is required for the gas used within EntryPoint and not covered by explicit gas limits
                // 当实际执行的gas和callGasLimit不同时，超过太多需要处罚，超过40000时，处罚超出的10%，直接加到actualGas里
                actualGas += _getUnusedGasPenalty(executionGasUsed, mUserOp.callGasLimit);
            }
            uint256 postOpUnusedGasPenalty;
            if (paymaster == address(0)) { // 退款地址，如果没有paymaster，则退款到sender
                refundAddress = mUserOp.sender;
            } else { // 如果有paymaster
                refundAddress = paymaster;
                if (context.length > 0) { // 且paymaster context返回不为空
                    actualGasCost = actualGas * gasPrice; // 计算实际gasCost
                    // 执行postOp签的gasLeft
                    uint256 postOpPreGas = gasleft();
                    // 不是postOpReverted，则可调用paymaster的postOp方法
                    if (mode != IPaymaster.PostOpMode.postOpReverted) {
                        // 执行方法，传入几个参数，gaslimit是paymasterPostOpGasLimit，其他参数是opmode，context，这一步之前所有步骤的actualGasCost和gasPrice
                        try IPaymaster(paymaster).postOp{
                                gas: mUserOp.paymasterPostOpGasLimit
                            }(mode, context, actualGasCost, gasPrice)
                        // solhint-disable-next-line no-empty-blocks
                        {} catch {
                            // 失败时获取原因
                            bytes memory reason = Exec.getReturnData(REVERT_REASON_MAX_LEN);
                            revert PostOpReverted(reason);
                        }
                    }
                    // Calculating a penalty for unused postOp gas
                    // note that if postOp is reverted, the maximum penalty (10% of postOpGasLimit) is charged.
                    // 计算postOp消耗的gas
                    uint256 postOpGasUsed = postOpPreGas - gasleft();
                    // 计算惩罚cost
                    postOpUnusedGasPenalty = _getUnusedGasPenalty(postOpGasUsed, mUserOp.paymasterPostOpGasLimit);
                }
            }
            // 实际gas消耗加上惩罚gas，再加上之前实际gas，得到现在的实际gas
            actualGas += preGas - gasleft() + postOpUnusedGasPenalty;
            // 计算cost
            actualGasCost = actualGas * gasPrice;
            uint256 prefund = opInfo.prefund;
            if (prefund < actualGasCost) { // 如果之前计算出来的prefund小于实际的(perfund前面已经扣款了，所以这里如果不够说明超花了，要拒绝)
                if (mode == IPaymaster.PostOpMode.postOpReverted) { // 如果mode是postOpReverted，则修改实际gascost是prefund，并触发事件。
                // 这种情况事务不会失败，但是执行会失败，没执行但是扣了款。惩罚策略。
                    actualGasCost = prefund; 
                    // 触发prefundTooLow事件
                    _emitPrefundTooLow(opInfo);
                    _emitUserOperationEvent(opInfo, false, actualGasCost, actualGas);
                } else { // 否则报INNER_REVERT_LOW_PREFUND并revert
                    assembly ("memory-safe") {
                        mstore(0, INNER_REVERT_LOW_PREFUND)
                        revert(0, 32)
                    }
                }
            } else { // 否则说明没问题，下面要处理退费。减去实际的费用，即为退费
                uint256 refund = prefund - actualGasCost;
                // 增加退费到账户中
                _incrementDeposit(refundAddress, refund);
                // 判断执行结果是否是成功
                bool success = mode == IPaymaster.PostOpMode.opSucceeded;
                // 触发事件
                _emitUserOperationEvent(opInfo, success, actualGasCost, actualGas);
            }
        } // unchecked
    }

    /**
     * The gas price this UserOp agrees to pay.
     * Relayer/block builder might submit the TX with higher priorityFee, but the user should not be affected.
     * @param mUserOp - The userOp to get the gas price from.
     * 和区块链计算一样，两者取小的
     */
    function _getUserOpGasPrice(
        MemoryUserOp memory mUserOp
    ) internal virtual view returns (uint256) {
        unchecked {
            uint256 maxFeePerGas = mUserOp.maxFeePerGas;
            uint256 maxPriorityFeePerGas = mUserOp.maxPriorityFeePerGas;
            return min(maxFeePerGas, maxPriorityFeePerGas + block.basefee);
        }
    }

    /**
     * The offset of the given bytes in memory.
     * @param data - The bytes to get the offset of.
     * 这里data在yul中使用时，表示的是内存位置，实际在solidity中则是增加了mload(offset)
     */
    function _getOffsetOfMemoryBytes(
        bytes memory data
    ) internal pure returns (uint256 offset) {
        assembly ("memory-safe") {
            offset := data
        }
    }

    /**
     * The bytes in memory at the given offset.
     * @param offset - The offset to get the bytes from.
     */
    function _getMemoryBytesFromOffset(
        uint256 offset
    ) internal pure returns (bytes memory data) {
        assembly ("memory-safe") {
            data := offset
        }
    }

    /**
     * save free memory pointer.
     * save "free memory" pointer, so that it can be restored later using restoreFreePtr.
     * This reduce unneeded memory expansion, and reduce memory expansion cost.
     * NOTE: all dynamic allocations between saveFreePtr and restoreFreePtr MUST NOT be used after restoreFreePtr is called.
     */
    function _getFreePtr() internal pure returns (uint256 ptr) {
        assembly ("memory-safe") {
            ptr := mload(0x40)
        }
    }

    /**
     * restore free memory pointer.
     * any allocated memory since saveFreePtr is cleared, and MUST NOT be accessed later.
     */
    function _restoreFreePtr(uint256 ptr) internal pure {
        assembly ("memory-safe") {
            mstore(0x40, ptr)
        }
    }

    function _getUnusedGasPenalty(uint256 gasUsed, uint256 gasLimit) internal virtual pure returns (uint256) {
        unchecked {
            // 获取处罚的gas，要求实际传入的callGasLimit和实际用的不要超过很多。如果超过不到40000则不处罚，返回0
            if (gasLimit <= gasUsed + PENALTY_GAS_THRESHOLD) {
                return 0;
            }
            uint256 unusedGas = gasLimit - gasUsed;
            // 如果超过40000，则处罚10%的未使用gas
            uint256 unusedGasPenalty = (unusedGas * UNUSED_GAS_PENALTY_PERCENT) / 100;
            return unusedGasPenalty;
        }
    }
}
