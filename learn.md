# EIP7702解析

仓库地址：https://github.com/HikariShine/account-abstraction/tree/learning

## 确定性部署合约Create2Factory

在 Create2Factory.ts中，直接使用合约地址：0x4e59b44847b379578588920ca78fbf26c0b4956c 来实现确定性部署，他在每个链上都有部署，代码在仓库：https://github.com/Arachnid/deterministic-deployment-proxy

其字节码如下(https://etherscan.io/address/0x4e59b44847b379578588920ca78fbf26c0b4956c#code)：
```
PUSH32 0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0 // 这个用于后面，相当于对某个值减去0x20
CALLDATASIZE // 拿到calldatasize
ADD // 和第一个值相减，相当于calldatasize-0x20
PUSH1 0x00
DUP2
PUSH1 0x20
DUP3
CALLDATACOPY // 把calldata copy到内存，从0x20 calldata开始copy，直到最后，长度是calldatasize-0x20
DUP1
CALLDATALOAD // 从calldata的索引0位置copy到栈内，作为salt使用
DUP3
DUP3
CALLVALUE // 取callvalue
CREATE2 // 执行create2，接受参数：value offset size salt
DUP1
ISZERO
ISZERO
PUSH1 0x39
JUMPI
DUP2
DUP3
REVERT
JUMPDEST
DUP1
DUP3
MSTORE
POP
POP
POP
PUSH1 0x14
PUSH1 0x0c
RETURN  // 从0x0c的offset开始返回20个字节，也就是合约地址，返回32个字节，从0x0c开始截取到最后就是合约地址
```
也就是说tx传入的数据，第一个unint256为salt，后面是字节码，最后返回的是部署好的地址，这就是一个确定性部署工厂合约。

## 原debugtrace脚本的问题及CREATE2的执行

原来的debug trace脚本如下：
```
{
        retVal: [],
        opcodeSeperator: " ",
        operateSeperator: ", ",
        returnValueSeperator: ": ",
        prevLog: {0: {op: "", index: -1, stack: []}, "depth": 0}, // key的索引是depth，op代表上一步的命令，index代表当前depth上一步的索引，stack代表上一步的栈
        // result is invoked when all the opcodes have been iterated over and returns
        // the final result of the tracing.
        result: function() { return this.retVal; },
        // fault is invoked when the actual execution of an opcode fails.
        fault: function(log, db) { },
        // step is invoked for every opcode that the VM executes.
        step: function(log, db) {
          if (this.prevLog.depth > log.getDepth()) { // 上一个的depth大于当前depth，说明是方法返回，清除之前的栈
            this.prevLog[this.prevLog.depth] = undefined
          } else if (this.prevLog.depth < log.getDepth()) { // 进入方法调用
            this.prevLog[this.prevLog.depth].index = this.retVal.length - 1
          }
          currentStackPrevLog = this.prevLog[log.getDepth()]
          if (currentStackPrevLog !== undefined) { // 如果当前栈内容是空，表示是刚进入这一个级别的栈，是step into，则不需要对上一步做任何操作
            switch(currentStackPrevLog.op) {
            case "ADD": case "MUL": case "SUB": case "DIV": case "SDIV": case "MOD": case "SMOD": case "ADDMOD": case "MULMOD": case "EXP":
            case "SIGNEXTEND": case "LT": case "GT": case "SLT": case "SGT": case "EQ": case "ISZERO": case "AND": case "OR": case "XOR":
            case "NOT": case "BYTE": case "SHL": case "SHR": case "SAR": case "SHA3": case "KECCAK256": case "ADDRESS": case "BALANCE": case "ORIGIN": case "CALLER":
            case "CALLVALUE": case "CALLDATALOAD": case "CALLDATASIZE": case "CODESIZE": case "GASPRICE": case "EXTCODESIZE":
            case "RETURNDATASIZE": case "EXTCODEHASH": case "BLOCKHASH": case "COINBASE": case "TIMESTAMP": case "NUMBER": case "DIFFICULTY":
            case "GASLIMIT": case "CHAINID": case "SELFBALANCE": case "BASEFEE": case "BLOBBASEFEE": case "MLOAD": case "SLOAD": case "TLOAD": case "PC": case "MSIZE": case "BLOBHASH": case "CLZ":
            case "GAS": case "PREVRANDAO":
              this.retVal[currentStackPrevLog.index] = this.retVal[currentStackPrevLog.index] + this.returnValueSeperator + bigInt(log.stack.peek(0)).toString(16);
              break;
            case "RETURNDATACOPY":
              offset = currentStackPrevLog.stack[0];
              length = currentStackPrevLog.stack[1];
              this.retVal[currentStackPrevLog.index] = this.retVal[currentStackPrevLog.index] + this.returnValueSeperator + toHex(log.memory.slice(offset, offset + length));
              break;
            case "CREATE": // 这个待确认
              this.retVal[currentStackPrevLog.index] = this.retVal[currentStackPrevLog.index] + this.returnValueSeperator + bigInt(log.stack.peek(0)).toString(16);
              break;
            case "CREATE2": // CREATE2返回的栈是合约地址
              this.retVal[currentStackPrevLog.index] = this.retVal[currentStackPrevLog.index] + this.returnValueSeperator + bigInt(log.stack.peek(0)).toString(16);
              break;
            case "CALL": case "CALLCODE": case "DELEGATECALL": case "STATICCALL":
              offset = currentStackPrevLog.stack[0];
              length = currentStackPrevLog.stack[1];
              this.retVal[currentStackPrevLog.index] = this.retVal[currentStackPrevLog.index] + this.returnValueSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + toHex(log.memory.slice(offset, offset + length));
              break;
            }
          }
          this.prevLog.depth = log.getDepth()
          this.prevLog[log.getDepth()] = {op: log.op.toString(), stack: [], index: -1};
          operator = "";
          opcodeText = " ".repeat((log.getDepth() - 1) * 2) + bigInt(log.getGas()).toString(16) + "> " + log.op.toString();
          switch(log.op.toString()) {
            case "ADDRESS": case "ORIGIN": case "CALLER": case "CALLVALUE": case "CALLDATASIZE": case "CODESIZE": case "GASPRICE": case "RETURNDATASIZE":
            case "COINBASE": case "TIMESTAMP": case "NUMBER": case "DIFFICULTY": case "GASLIMIT": case "CHAINID": case "SELFBALANCE": case "BASEFEE": case "BLOBBASEFEE":
            case "PC": case "MSIZE": case "GAS": case "STOP": case "PREVRANDAO":
            // case "JUMPDEST":
                this.retVal.push(opcodeText);
                break;
            case "ISZERO": case "NOT": case "BALANCE": case "EXTCODESIZE": case "EXTCODEHASH": case "BLOCKHASH":
            case "MLOAD": case "SLOAD": case "TLOAD": case "SELFDESTRUCT": case "CALLDATALOAD": case "BLOBHASH": case "CLZ":
            // case "JUMP": case "POP":
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16));
                break;
            case "ADD": case "MUL": case "ADD": case "SUB": case "DIV": case "SDIV": case "MOD": case "SMOD": case "EXP": case "SIGNEXTEND":
            case "LT": case "GT": case "SLT": case "SGT": case "EQ": case "AND": case "OR": case "XOR": case "BYTE": case "SHL": case "SHR": case "SAR":
            case "MSTORE": case "MSTORE8": case "SSTORE": case "TSTORE": case "JUMPI":
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(1)).toString(16));
                break;
            case "ADDMOD": case "MULMOD": case "CODECOPY":
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(1)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(2)).toString(16));
                break;
            case "SHA3": case "KECCAK256":
                offset = log.stack.peek(0).valueOf();
                length = log.stack.peek(1).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "MCOPY":
                destOffset = log.stack.peek(0).valueOf();
                offset = log.stack.peek(1).valueOf();
                length = log.stack.peek(2).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + destOffset + this.operateSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "CALLDATACOPY":
                destOffset = log.stack.peek(0).valueOf();
                offset = log.stack.peek(1).valueOf();
                length = log.stack.peek(2).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + destOffset + this.operateSeperator + offset + this.operateSeperator + length + this.operateSeperator + toHex(log.contract.getInput()).substring(offset * 2 + 2, offset * 2 + length * 2 + 2));
                break;
            case "EXTCODECOPY":
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(1)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(2)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(3)).toString(16));
                break;
            case "RETURNDATACOPY":
                this.prevLog[log.getDepth()].stack.push(log.stack.peek(1).valueOf());
                this.prevLog[log.getDepth()].stack.push(log.stack.peek(2).valueOf());
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(1)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(2)).toString(16));
                break;
            case "CREATE":
                offset = log.stack.peek(1).valueOf();
                length = log.stack.peek(2).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "CREATE2":
                offset = log.stack.peek(1).valueOf();
                length = log.stack.peek(2).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + bigInt(log.stack.peek(0)).toString(16) + this.operateSeperator + bigInt(log.stack.peek(3)).toString(16) + this.operateSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "RETURN":
                offset = log.stack.peek(0).valueOf();
                length = log.stack.peek(1).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "REVERT":
                offset = log.stack.peek(0).valueOf();
                length = log.stack.peek(1).valueOf();
                this.retVal.push(opcodeText + this.opcodeSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "CALL": case "CALLCODE":
                gas = bigInt(log.stack.peek(0)).toString(16);
                addr = bigInt(log.stack.peek(1)).toString(16);
                value = bigInt(log.stack.peek(2)).toString(16);
                offset = log.stack.peek(3).valueOf();
                length = log.stack.peek(4).valueOf();
                this.prevLog[log.getDepth()].stack.push(log.stack.peek(5).valueOf());
                this.prevLog[log.getDepth()].stack.push(log.stack.peek(6).valueOf());
                this.retVal.push(opcodeText + this.opcodeSeperator  + addr + this.operateSeperator + value + this.operateSeperator + gas + this.operateSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "DELEGATECALL": case "STATICCALL":
                gas = bigInt(log.stack.peek(0)).toString(16);
                addr = bigInt(log.stack.peek(1)).toString(16);
                offset = log.stack.peek(2).valueOf();
                length = log.stack.peek(3).valueOf();
                this.prevLog[log.getDepth()].stack.push(log.stack.peek(4).valueOf());
                this.prevLog[log.getDepth()].stack.push(log.stack.peek(5).valueOf());
                this.retVal.push(opcodeText + this.opcodeSeperator  + addr + this.operateSeperator + gas + this.operateSeperator + toHex(log.memory.slice(offset, offset + length)));
                break;
            case "LOG4":
                operator = this.operateSeperator + bigInt(log.stack.peek(5)).toString(16);
            case "LOG3":
                operator = this.operateSeperator + bigInt(log.stack.peek(4)).toString(16) + operator;
            case "LOG2":
                operator = this.operateSeperator + bigInt(log.stack.peek(3)).toString(16) + operator;
            case "LOG1":
                operator = this.operateSeperator + bigInt(log.stack.peek(2)).toString(16) + operator;
            case "LOG0":
                offset = log.stack.peek(0).valueOf();
                length = log.stack.peek(1).valueOf();
                operator = toHex(log.memory.slice(offset, offset + length)) + operator;
                this.retVal.push(opcodeText + this.opcodeSeperator + operator);
                break;
            default: break;
            }
        this.prevLog[log.getDepth()].index = this.retVal.length - 1; // 每次最后，需要把上一个栈的最后一条索引更新为retVal的索引
        }
      }
```

这里再提一句，create2命令传过去的字节码内容，过程是先创建一个合约，这个合约地址提前确定。然后把create2参数字节码作为这个合约的字节码，开始执行。注意这个是临时的，要求这个字节码最后使用RETURN指令返回内存位置和长度，这个返回值会重新覆盖这个新合约的code，并永久保存到链上。

另外create和create2和其他call不一样的在于，他们的return是字节码，需要部署到链上，同时他们自身会在调用结束时把刚才的合约地址放到栈顶，这个是create和create2指令自带的功能。

# 几种常见编码方式

RLP编码：是以太坊中用于序列化数据的主要编码方案，如和链上交互时的交易数据就是RLP编码，之后再对编码数据做签名提交。还有CREATE合约地址计算，也是用RLP编码

ABI编码：和区块链合约方法交互时传入的方法参数编码方式

solidity字节码执行中的字符串编码：
1. 短字符串的存储优化（EVM存储布局）。规则（EIP-1153 / Solc 0.8.13+）长度 ≤ 31 字节：
- 长度 ≤ 31 字节：存储在单个存储槽中
- 格式：[数据][长度*2]（小端存储）

solidity storage编码：对于数组等不定长类型的编码：


# selfdestruct的余额转移

这个转移是强制的，如果对方是一个合约，也不会触发对方的receive方法。

# 尝试使用EIP7702的一个交易

https://bscscan.com/tx/0x8aa739480d5b43c0eff4e2fbc13185ec4e0232a5f0f250441b083d947d8f18c1

里面包含了两个功能：
1. 设置自己的代理合约为metamask的代理合约：0x63c0c19a282a1B52b07dD5a65b58948A07DAE32B
2. 调用自己的execute(bytes32 proposalId, bytes actions) 方法，使用代理合约执行交易

这里直接授权加交易同时执行了，钱包端做的事情是把这两个交易合并数据并加签生成调用参数，然后调用自己传入这个数据(实际上可以用其他的账号发起这个交易，因为我这里的数据都是用当前账号签名的，也就是可以让别人代付手续费，最后从我的交易中扣除这个手续费即可)

事务数据在eip7702tx.txt，通过curl查看事务详情：
```
curl --location --request GET 'https://api.zan.top/bsc-mainnet' \
--header 'Content-Type: application/json' \
--data '{
    "jsonrpc": "2.0",
    "method": "eth_getTransactionByHash",
    "params": [
        "0x8aa739480d5b43c0eff4e2fbc13185ec4e0232a5f0f250441b083d947d8f18c1"
    ],
    "id": 0
}'

{
    "jsonrpc": "2.0",
    "id": 0,
    "result": {
        "type": "0x4",
        "chainId": "0x38",
        "nonce": "0x8",
        "gas": "0x47a7e",
        "maxFeePerGas": "0x2faf080",
        "maxPriorityFeePerGas": "0x2faf080",
        "to": "0x8f0b7e0dbf21d154bfc0f00e5d7b193a9a0e3d6a",
        "value": "0x0",
        "accessList": [],
        "authorizationList": [
            {
                "chainId": "0x38",
                "address": "0x63c0c19a282a1b52b07dd5a65b58948a07dae32b",
                "nonce": "0x9",
                "yParity": "0x1", // v拆分为yParity和chainId
                "r": "0x5ec3c327c80f40a9dd5b8a4b9ce67ef1bb00088b55680f2f1b297a72aeb46f8c",
                "s": "0x637f29e0b721a6e210233764f4583f0476e1acc662f04865712e3182c8e7809d"
            }
        ],
        "input": "省略",
        "r": "0x72d23a23ac89e95e87a4de96390f98a0f58a6bd7fbd31b6a18bb18ee3cb97313",
        "s": "0x2321d4fc1d2472af83c1b2178cd794b59593e52691b6b925fc2ae174d980174",
        "yParity": "0x1", // 这个是原来的v参数，拆分成了chainId和yParity参数，v参数下面还有保留是为了做兼容
        "v": "0x1",
        "hash": "0x8aa739480d5b43c0eff4e2fbc13185ec4e0232a5f0f250441b083d947d8f18c1",
        "blockHash": "0xb1d8535c8662bd55c7bdfabd606bd232276e00d7d16de1bfdd7a6b507c3c785e",
        "blockNumber": "0x46ac763",
        "transactionIndex": "0x14",
        "from": "0x8f0b7e0dbf21d154bfc0f00e5d7b193a9a0e3d6a",
        "gasPrice": "0x2faf080"
    }
}
```
可以看到这个交易里直接包含了设置代理的信息

# EIP4337相关交易 

https://bscscan.com/address/0x4337084d9e255ff0702461cf8895ce9e3b5ff108

参考这个合约，这个还是4337的entrypoint合约，目前还有在用的。不过很多都升级eip7702了，直接设置代理合约为entrypoint合约。

# EIP7702 tokenpocket实现

我们看TokenPocket对7702的实现，首先是授权事务：https://bscscan.com/tx/0x65217310cd30c2882018d3e33e272b6846936f9480670d97b8d9e0f79c50c8e4

授权给了地址：https://bscscan.com/address/0xcc0c946EecF01A4Bc76Bc333Ea74CEb04756f17b

这个的源码是对本仓库Simple7702Account.sol的实现

```
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "../lib/account-abstraction/contracts/accounts/Simple7702Account.sol";

contract TokenPocketSimple7702Account is Simple7702Account {

    event ExecuteFailures(uint256 indexed index);

    function executeBatchAndSkipFailures(Call[] calldata calls) virtual external {
        _requireForExecute();

        uint256 callsLength = calls.length;
        for (uint256 i = 0; i < callsLength; i++) {
            Call calldata call = calls[i];
            bool success = Exec.call(call.target, call.value, call.data, gasleft());
            if (!success) {
                emit ExecuteFailures(i);
            }
        }
    }
}
```
只是增加了一个跳过失败的功能。这个合约使用的EntryPoint就是标准合约地址：0x4337084D9E255Ff0702461CF8895CE9E3b5Ff108

在没有EIP7702的时候，每个EOA账号都会部署一个合约钱包账号，也就是之前的SimpleAccount。在EIP7702之后，只需要全局部署一个Simple7702Account，为每个账户设置代理合约为这个合约即可。这两个合约都继承自BaseAccount。

## 原始交易对象(js端)

场地	类型	描述
sender	地址	发起此操作的帐户
nonce	uint256	使用序列号防止重放攻击
factory?: string 用于部署账户合约的代码（如果尚未部署）
factoryData?: BytesLike 用于部署账户合约的代码（如果尚未部署）
callData	字节	账户合约执行所需数据
callGasLimit	uint256	主执行调用的 Gas 限制
verificationGasLimit	uint256	验证阶段的气体限值
preVerificationGas	uint256	用户为预验证支付的燃气费
maxFeePerGas	uint256	每单位燃气最高总费用（类似于 EIP-1559）
maxPriorityFeePerGas	uint256	每笔加油费用最高优先费（给验票员的小费）
paymaster	地址	支付方合同中关于赞助天然气的可选地址
paymasterData	字节	支付主管的补充数据
paymasterSignature?: BytesLike
paymasterVerificationGasLimit	uint256	支付方验证的燃气限额
paymasterPostOpGasLimit	uint256	支付方术后处理气体限额
signature	字节	授权操作的签名

和合约交互时，需要对上面结构做打包以节省gas，打包后结构如下：

export interface PackedUserOperation {
  sender: typ.address
  nonce: typ.uint256
  initCode: typ.bytes
  callData: typ.bytes
  accountGasLimits: typ.bytes32
  preVerificationGas: typ.uint256
  gasFees: typ.bytes32
  paymasterAndData: typ.bytes
  signature: typ.bytes
}

打包逻辑如下：
- initCode = hexConcat([userOp.factory, userOp.factoryData ?? '0x'])
- const accountGasLimits = packAccountGasLimits(userOp.verificationGasLimit, userOp.callGasLimit)
- const gasFees = packAccountGasLimits(userOp.maxPriorityFeePerGas, userOp.maxFeePerGas)
- paymasterAndData = packPaymasterData(
      userOp.paymaster,
      userOp.paymasterVerificationGasLimit!,
      userOp.paymasterPostOpGasLimit!,
      userOp.paymasterData,
      userOp.paymasterSignature,
      forSigning
    )




# 语法 bytes32 transient private currentUserOpHash

evm方法执行时，每进入一个方法，memory和stack都会被创建新的，也就是说每一个栈帧的memory和stack不共享。

在EntryPoint.sol中，这个语法是Solidity 0.8.13+引入的关键字

- 表示该变量是"临时"的，不会持久化到区块链存储中
- 只存在于交易执行期间，执行结束后数据消失
- 不会占用存储插槽，不消耗Gas（与传统存储变量相比）
- 类似于内存变量，但语法上声明为状态变量

例如有一个A合约，调用B合约，此时B如果想获取A合约中的某个变量值，在内存中是不行的，因为子栈里不和上一层栈共用内存。在storage上成本又高，这个时候就可以用这个transient声明。

这个整体功能是基于transient storage来实现的，这个storage是 evm哪个版本引入的。

新增的字节码TSTORE和TLOAD是用来操作transient storage，他和storage是两片区域。

transient：介于storage和memory之间。它像storage一样可以在函数调用之间持久存在（即使跨合约调用），但不像storage那样持久化到区块链状态中。交易开始时为空，交易结束时自动清除所有transient数据。

Transient storage的概念源于EIP-1153（Transient storage opcodes），该提案于2018年6月15日首次发布。 作者是Alex Beregszaszi和Paweł Bylica，旨在引入TSTORE和TLOAD操作码，以提供一种不持久化的存储机制，类似于传统编程中的"scratch space"（临时空间）

2023年，EIP-1153被纳入Ethereum的Dencun（也称Cancun-Deneb）硬分叉升级计划。 该升级于2024年3月13日正式上线主网。 Dencun升级的其他关键EIP包括EIP-4844（proto-danksharding），但EIP-1153专注于存储优化。

Solidity支持：Solidity编译器从版本0.8.24开始正式支持transient关键字和相关操作码。该版本于2024年1月26日发布。 后续版本如0.8.28（2024年10月）进一步完善了支持。

实际影响：自2024年起，transient storage被广泛用于优化合约，如在DeFi、账户抽象和Layer2解决方案中。研究显示，它能显著降低gas费用，尤其在复杂交易中。

# 构造方法执行时

构造方法执行时，当前合约地址的代码长度为0，只有最后返回的时候才写入代码。

# Initializable.sol 的分析

```
modifier initializer() {
    // solhint-disable-next-line var-name-mixedcase
    InitializableStorage storage $ = _getInitializableStorage();

    // Cache values to avoid duplicated sloads
    bool isTopLevelCall = !$._initializing;
    uint64 initialized = $._initialized;

    // Allowed calls:
    // - initialSetup: the contract is not in the initializing state and no previous version was
    //                 initialized
    // - construction: the contract is initialized at version 1 (no reininitialization) and the
    //                 current contract is just being deployed
    bool initialSetup = initialized == 0 && isTopLevelCall;
    bool construction = initialized == 1 && address(this).code.length == 0; // 如果代码长度为0，表示在构造方法执行中，加上initialized == 1是为了判断在构造方法执行时存在重入，这个也是允许的。但非构造方法执行时就禁止重入(其实也不是允许重入，而是允许执行多个initializer标记的方法)
    // 举个例子，在构造方法执行时，先执行了A，A里面执行了B，这两个方法都标记为了initializer，此时在执行A时，isTopLevelCall为true，construction为false。
    // 进入下面逻辑，_initialized设置为1，_initializing为true。然后进入A方法体调用，A方法里调用了B方法，又进入此修饰符，isTopLevelCall为false，construction为true，可以正常继续执行。
    // 或者先调方法A，再调方法B，不是嵌套调用，此时construction为true也能生效。
    // 也就是说允许构造方法执行过程中的多次初始化调用，且多次调用要求initialized只能为1，大于1表示合约已经构造好了，不能再次调用(用于可升级合约的再次初始化)。
    // 另外如果合约的初始化没有在构造过程中执行，那么也是有机会再次执行一次初始化方法的，但是此时要求只能有一个初始化方法，不允许嵌套或者多次调用，此时生效的是initialSetup。要求initialized为0且是顶级调用。非顶级调用此时都会变成initialized为1。
    // 所以这个使用场景只有两个：
    // 1. 构造方法时执行的各种初始化方法
    // 2. 构造方法为空，不执行任何初始化方法(一般CREATE2)，合约部署后调用一次初始化方法

    if (!initialSetup && !construction) {
        revert InvalidInitialization();
    }
    $._initialized = 1;
    if (isTopLevelCall) {
        $._initializing = true;
    }
    _;
    if (isTopLevelCall) {
        $._initializing = false;
        emit Initialized(1);
    }
}
```
同时里面还有一个reinitializer修饰符
```
modifier reinitializer(uint64 version) { // 该方法用于标记可重新执行初始化的方法
    // solhint-disable-next-line var-name-mixedcase
    InitializableStorage storage $ = _getInitializableStorage();

    if ($._initializing || $._initialized >= version) { // 版本只能升级
        revert InvalidInitialization();
    }
    $._initialized = version;
    $._initializing = true;
    _;
    $._initializing = false;
    emit Initialized(version);
}
```
## 核心设计理念

Initializable合约解决了可升级合约初始化问题：传统合约使用构造函数初始化，但可升级合约（通过代理模式）无法使用构造函数。Initializable提供了在代理模式下安全初始化的机制

## 使用场景

1. 实现合约部署
SimpleAccount.sol中使用：
```
constructor(IEntryPoint anEntryPoint) {
    _entryPoint = anEntryPoint;
    _disableInitializers();
    // 构造函数中设置不可变变量。关键：调用 _disableInitializers() 后锁定实现合约，防止直接调用实现合约，要调用只能通过delegatecall来实现
}
```
2. 代理合约创建
代理合约通过delegatecall调用实现合约，但此时实现合约已被锁定。

3. 初始化调用
```
function initialize(address anOwner) public virtual initializer {
    _initialize(anOwner);
}
```

reinitializer modifier 增加了版本控制，允许分阶段升级：典型使用场景：合约升级时添加新功能。假设我们有一个简单的代币合约，随着业务发展需要添加新的功能模块：
```
contract MyTokenV1 is ERC20Upgradeable, Initializable {
    function initialize(string memory name, string memory symbol) 
        public initializer 
    {
        __ERC20_init(name, symbol);
    }
}
```
V2 版本的合约（添加了奖励功能）
```
contract MyTokenV2 is MyTokenV1, ERC20PermitUpgradeable {
    uint256 public rewardRate;  // 新增的奖励率变量
    
    // V2版本的初始化函数
    function initializeV2(uint256 _rewardRate) 
        public reinitializer(2)  // 指定版本2
    {
        __ERC20Permit_init("MyToken");
        rewardRate = _rewardRate;
    }
    
    // 新增的奖励功能
    function claimReward() external {
        // 奖励逻辑
    }
}
```
工作流程
V1部署和初始化： 部署代理合约 -> 调用 initialize("MyToken", "MTK")   // _initialized = 1

升级到V2：通过代理调用 upgradeTo(MyTokenV2地址)

V2初始化：调用 initializeV2(100)    // 检查：_initialized = 1 < 2，允许执行   // 执行后：_initialized = 2

为什么需要 reinitializer？
- 版本控制：确保初始化按正确顺序执行
- 防止跳跃：不能从V1直接跳到V3，必须按顺序升级
- 避免重复初始化：同一版本不能初始化多次
- 支持渐进式部署：允许分阶段添加功能


# 关于SimpleAccountFactory和SimpleAccount的部署

首先SimpleAccountFactory使用确定性部署，部署地址为：https://etherscan.io/address/0x13e9ed32155810fdbd067d4522c492d6f68e5944

他的部署事务为：https://etherscan.io/tx/0x9d6eda1cf3fc37b7e0c0ec258f2f9c51454f179b6c1b12a3204470fd71492144

可以看到这个合约构造过程中创建了一个SimpleAccount合约：
```
contract SimpleAccountFactory {
    SimpleAccount public immutable accountImplementation;
    ISenderCreator public immutable senderCreator;

    error NotSenderCreator(address msgSender, address entity, address senderCreator);

    constructor(IEntryPoint _entryPoint) {
        accountImplementation = new SimpleAccount(_entryPoint); // 这个工厂部署后，accountImplementation就有了
        // 注意此时SimpleAccout的字节码中已经有entryPoint了，因为immutable _entryPoint声明，令字节码中的_entryPoint变量直接就是地址了
        // 所以这里的accountImplementation字节码中已经包含了entryPoint地址
        senderCreator = _entryPoint.senderCreator();
    }
}
```
他的实现是这样的，构造tx中，传入的数据包含SimpleAccountFactory的字节码和SimpleAccount的字节码，构造函数执行过程中，先执行Factory的deploy字节码，过程中调用create字节码执行构建，传入deploy字节码，开始执行这段字节码，最后返回部署后字节码以及部署地址。

create指令创建的合约地址是创建者地址加上nonce的keccak256。

创建好的合约地址是：https://etherscan.io/address/0x28426d752372d68d34340bd94390950dce3c9ec3#code

在合约0x13e9ed32155810fdbd067d4522c492d6f68e5944的构造函数中创建了新合约，此时新合约的地址是通过 keccak256(rlp(创建者地址,nonce))[12:] 计算的。创建者地址为调用合约创建指令的合约地址，也就是0x13e9ed32155810fdbd067d4522c492d6f68e5944，nonce是该合约创建了几个合约，如果创建地址是合约，索引从1开始。如果是eoa，则直接取sender的nonce。

所以这里的合约地址计算是： keccak256(rlp(0x13e9ed32155810fdbd067d4522c492d6f68e5944,1))[12:]，得到的结果也是对的

其实还有一种构建方式，可以直接用create2：
```
ret = SimpleAccount(payable(new ERC1967Proxy{salt : bytes32(salt)}(
        address(accountImplementation),
        abi.encodeCall(SimpleAccount.initialize, (owner))
    )));
```
这里创建ERC1967Proxy合约是使用了确定性部署，指定了salt。

在创建SimpleAccountFactory的tx中，数据为：
```
0x000000000000000000000000000000000000000000000000000000000000000060c0806040523461010d57602081612433803803809161001f8285610138565b83398101031261010d57516001600160a01b0381169081900361010d57604051611a5a808201906001600160401b038211838310176101245760209183916109d983398481520301905ff08015610119576080526040516213997160e71b815290602090829060049082905afa908115610119575f916100d3575b5060a05260405161087d908161015c823960805181818160e60152818161037d01526104df015260a05181818161015201526102b20152f35b90506020813d602011610111575b816100ee60209383610138565b8101031261010d57516001600160a01b038116810361010d575f61009a565b5f80fd5b3d91506100e1565b6040513d5f823e3d90fd5b634e487b7160e01b5f52604160045260245ffd5b601f909101601f19168101906001600160401b038211908210176101245760405256fe6080806040526004361015610012575f80fd5b5f3560e01c90816309ccb8801461010a5750806311464fbe1461009c5780635fbfb9cf1461008357638cb84e1814610048575f80fd5b3461007f57602061006161005b36610176565b9061044b565b73ffffffffffffffffffffffffffffffffffffffff60405191168152f35b5f80fd5b3461007f57602061006161009636610176565b9061029b565b3461007f575f7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261007f57602060405173ffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000168152f35b3461007f575f7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261007f5760209073ffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000168152f35b7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc604091011261007f5760043573ffffffffffffffffffffffffffffffffffffffff8116810361007f579060243590565b90601f7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0910116810190811067ffffffffffffffff82111761020857604052565b7f4e487b71000000000000000000000000000000000000000000000000000000005f52604160045260245ffd5b90601f602060609473ffffffffffffffffffffffffffffffffffffffff7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0941685526040828601528051918291826040880152018686015e5f8582860101520116010190565b73ffffffffffffffffffffffffffffffffffffffff7f00000000000000000000000000000000000000000000000000000000000000001633036103ed576102e2828261044b565b803b6103d1575073ffffffffffffffffffffffffffffffffffffffff604051917fc4d66de80000000000000000000000000000000000000000000000000000000060208401521660248201526024815261033d6044826101c7565b604051906102a88083019183831067ffffffffffffffff8411176102085783926103a3926105a0853973ffffffffffffffffffffffffffffffffffffffff7f00000000000000000000000000000000000000000000000000000000000000001690610235565b03905ff580156103c65773ffffffffffffffffffffffffffffffffffffffff1690565b6040513d5f823e3d90fd5b73ffffffffffffffffffffffffffffffffffffffff1692915050565b60646040517f08c379a000000000000000000000000000000000000000000000000000000000815260206004820152602060248201527f6f6e6c792063616c6c61626c652066726f6d2053656e64657243726561746f726044820152fd5b600b73ffffffffffffffffffffffffffffffffffffffff926055926102a8906105806040519261047e60208201856101c7565b80845260208401906105a0823987604051937fc4d66de8000000000000000000000000000000000000000000000000000000006020860152166024840152602483526104cb6044846101c7565b60206040519361053185610505848201938d7f00000000000000000000000000000000000000000000000000000000000000001685610235565b037fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe081018752866101c7565b60405194859383850197518091895e840190838201905f8252519283915e01015f8152037fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe081018352826101c7565b5190209060405191604083015260208201523081520160ff815320169056fe60806040526102a88038038061001481610168565b92833981016040828203126101645781516001600160a01b03811692909190838303610164576020810151906001600160401b03821161016457019281601f8501121561016457835161006e610069826101a1565b610168565b9481865260208601936020838301011161016457815f926020809301865e86010152823b15610152577f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc80546001600160a01b031916821790557fbc7cd75a20ee27fd9adebab32041f755214dbc6bffa90cc0225b39da2e5c2d3b5f80a282511561013a575f8091610122945190845af43d15610132573d91610113610069846101a1565b9283523d5f602085013e6101bc565b505b604051608d908161021b8239f35b6060916101bc565b50505034156101245763b398979f60e01b5f5260045ffd5b634c9c8ce360e01b5f5260045260245ffd5b5f80fd5b6040519190601f01601f191682016001600160401b0381118382101761018d57604052565b634e487b7160e01b5f52604160045260245ffd5b6001600160401b03811161018d57601f01601f191660200190565b906101e057508051156101d157805190602001fd5b63d6bda27560e01b5f5260045ffd5b81511580610211575b6101f1575090565b639996b31560e01b5f9081526001600160a01b0391909116600452602490fd5b50803b156101e956fe60806040525f8073ffffffffffffffffffffffffffffffffffffffff7f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc5416368280378136915af43d5f803e156053573d5ff35b3d5ffdfea264697066735822122012ef914fc5c0fe0eff95047a7f10780a737a1ca4f30269b985bcf38a18e4d23464736f6c634300081c0033a264697066735822122066c9a94ba9d56842fb888dc2cf77cab726a70ab7553a9d08125d4ea7c35a9fd064736f6c634300081c003360c03461014757601f611a5a38819003918201601f19168301916001600160401b0383118484101761014b5780849260209460405283398101031261014757516001600160a01b0381168103610147573060805260a0525f516020611a3a5f395f51905f525460ff8160401c16610138576002600160401b03196001600160401b038216016100e2575b6040516118da908161016082396080518181816108c401526109b8015260a0518181816101f0015281816103a7015281816105960152818161078601528181610cf501528181610dca0152818161102601526115130152f35b6001600160401b0319166001600160401b039081175f516020611a3a5f395f51905f52556040519081527fc7f505b2f371ae2175ee4913f4499e1f2633a7b5936321eed1cdaeb6115181d290602090a15f610089565b63f92ee8a960e01b5f5260045ffd5b5f80fd5b634e487b7160e01b5f52604160045260245ffdfe608080604052600436101561001c575b50361561001a575f80fd5b005b5f905f3560e01c90816301ffc9a71461117157508063150b7a02146110e457806319822f7c14610f9e57806334fcd5be14610e4e5780634a58db1914610d895780634d44560d14610c845780634f1ef2861461093c57806352d1902d1461087e5780638da5cb5b1461082d578063ad3cb1cc146107aa578063b0d691fe1461073b578063b61d27f6146106a1578063bc197c81146105cf578063c399ec881461051d578063c4d66de81461026d578063d087d288146101715763f23a6e610361000f573461016e5760a07ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e5761011661125e565b5061011f611281565b5060843567ffffffffffffffff811161016c576101409036906004016112a4565b505060206040517ff23a6e61000000000000000000000000000000000000000000000000000000008152f35b505b80fd5b503461016e57807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e57604051907f35567e1a00000000000000000000000000000000000000000000000000000000825230600483015280602483015260208260448173ffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000165afa908115610261579061022a575b602090604051908152f35b506020813d602011610259575b8161024460209383611303565b81010312610255576020905161021f565b5f80fd5b3d9150610237565b604051903d90823e3d90fd5b503461016e5760207ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e576102a561125e565b7ff0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00549060ff8260401c16159167ffffffffffffffff811680159081610515575b600114908161050b575b159081610502575b506104da5790818360017fffffffffffffffffffffffffffffffffffffffffffffffff000000000000000073ffffffffffffffffffffffffffffffffffffffff9516177ff0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a0055610485575b501690817fffffffffffffffffffffffff00000000000000000000000000000000000000008454161783556040519173ffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000167f47e55c76e7a6f1fd8996a1da8008c1ea29699cca35e7bcd057f2dec313b6e5de8580a36103f3575080f35b60207fc7f505b2f371ae2175ee4913f4499e1f2633a7b5936321eed1cdaeb6115181d2917fffffffffffffffffffffffffffffffffffffffffffffff00ffffffffffffffff7ff0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a0054167ff0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a005560018152a180f35b7fffffffffffffffffffffffffffffffffffffffffffffff0000000000000000001668010000000000000001177ff0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00555f610361565b6004847ff92ee8a9000000000000000000000000000000000000000000000000000000008152fd5b9050155f6102f7565b303b1591506102ef565b8491506102e5565b503461016e57807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e57604051907f70a0823100000000000000000000000000000000000000000000000000000000825230600483015260208260248173ffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000165afa908115610261579061022a57602090604051908152f35b503461016e5760a07ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e5761060761125e565b50610610611281565b5060443567ffffffffffffffff811161016c576106319036906004016112d2565b505060643567ffffffffffffffff811161016c576106539036906004016112d2565b505060843567ffffffffffffffff811161016c576106759036906004016112a4565b505060206040517fbc197c81000000000000000000000000000000000000000000000000000000008152f35b503461016e5760607ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e57806106da61125e565b60443567ffffffffffffffff81116107375782916106ff6107129236906004016112a4565b92906107096114fc565b5a9336916113ab565b916020835193019160243591f1156107275780f35b61072f6115c1565b602081519101fd5b5050fd5b503461016e57807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e57602060405173ffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000168152f35b503461016e57807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e57506108296040516107eb604082611303565b600581527f352e302e3000000000000000000000000000000000000000000000000000000060208201526040519182916020835260208301906113e1565b0390f35b503461016e57807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e5773ffffffffffffffffffffffffffffffffffffffff6020915416604051908152f35b503461016e57807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e5773ffffffffffffffffffffffffffffffffffffffff7f00000000000000000000000000000000000000000000000000000000000000001630036109145760206040517f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc8152f35b807fe07c8dba0000000000000000000000000000000000000000000000000000000060049252fd5b5060407ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e5761096f61125e565b9060243567ffffffffffffffff811161016c573660238201121561016c576109a19036906024816004013591016113ab565b73ffffffffffffffffffffffffffffffffffffffff7f000000000000000000000000000000000000000000000000000000000000000016803014908115610c42575b50610c1a576109f06115db565b73ffffffffffffffffffffffffffffffffffffffff831690604051937f52d1902d000000000000000000000000000000000000000000000000000000008552602085600481865afa80958596610be2575b50610a7257602484847f4c9c8ce3000000000000000000000000000000000000000000000000000000008252600452fd5b9091847f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc8103610bb75750813b15610b8c57807fffffffffffffffffffffffff00000000000000000000000000000000000000007f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc5416177f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc557fbc7cd75a20ee27fd9adebab32041f755214dbc6bffa90cc0225b39da2e5c2d3b8480a28151839015610b595780836020610b5595519101845af4610b4f6114cd565b9161180b565b5080f35b50505034610b645780f35b807fb398979f0000000000000000000000000000000000000000000000000000000060049252fd5b7f4c9c8ce3000000000000000000000000000000000000000000000000000000008452600452602483fd5b7faa1d49a4000000000000000000000000000000000000000000000000000000008552600452602484fd5b9095506020813d602011610c12575b81610bfe60209383611303565b81010312610c0e5751945f610a41565b8480fd5b3d9150610bf1565b6004827fe07c8dba000000000000000000000000000000000000000000000000000000008152fd5b905073ffffffffffffffffffffffffffffffffffffffff7f360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc541614155f6109e3565b503461016e5760407ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261016e578060043573ffffffffffffffffffffffffffffffffffffffff8116809103610d8657610cde6115db565b73ffffffffffffffffffffffffffffffffffffffff7f00000000000000000000000000000000000000000000000000000000000000001690813b156107375782916044839260405194859384927f205c2878000000000000000000000000000000000000000000000000000000008452600484015260243560248401525af18015610d7b57610d6a5750f35b81610d7491611303565b61016e5780f35b6040513d84823e3d90fd5b50fd5b505f7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc3601126102555773ffffffffffffffffffffffffffffffffffffffff7f000000000000000000000000000000000000000000000000000000000000000016803b15610255575f602491604051928380927fb760faf900000000000000000000000000000000000000000000000000000000825230600483015234905af18015610e4357610e37575080f35b61001a91505f90611303565b6040513d5f823e3d90fd5b346102555760207ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc3601126102555760043567ffffffffffffffff811161025557610e9d9036906004016112d2565b610ea56114fc565b5f7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa183360301905b8281101561001a578060051b8401358281121561025557840180359073ffffffffffffffffffffffffffffffffffffffff82168203610255575f9181610f25610f1a604086950183611424565b91905a9236916113ab565b926020808551950193013591f115610f3f57600101610ecd565b60018303610f4f5761072f6115c1565b610f576115c1565b90610f9a6040519283927f5a15467500000000000000000000000000000000000000000000000000000000845260048401526040602484015260448301906113e1565b0390fd5b346102555760607ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc3601126102555760043567ffffffffffffffff8111610255576101207ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc82360301126102555760443573ffffffffffffffffffffffffffffffffffffffff7f00000000000000000000000000000000000000000000000000000000000000001633036110865761105e60209260243590600401611475565b908061106e575b50604051908152f35b5f80808093335af15061107f6114cd565b5082611065565b60646040517f08c379a000000000000000000000000000000000000000000000000000000000815260206004820152601c60248201527f6163636f756e743a206e6f742066726f6d20456e747279506f696e74000000006044820152fd5b346102555760807ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc3601126102555761111b61125e565b50611124611281565b5060643567ffffffffffffffff8111610255576111459036906004016112a4565b505060206040517f150b7a02000000000000000000000000000000000000000000000000000000008152f35b346102555760207ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc36011261025557600435907fffffffff00000000000000000000000000000000000000000000000000000000821680920361025557817f150b7a020000000000000000000000000000000000000000000000000000000060209314908115611234575b811561120a575b5015158152f35b7f01ffc9a70000000000000000000000000000000000000000000000000000000091501483611203565b7f4e2312e000000000000000000000000000000000000000000000000000000000811491506111fc565b6004359073ffffffffffffffffffffffffffffffffffffffff8216820361025557565b6024359073ffffffffffffffffffffffffffffffffffffffff8216820361025557565b9181601f840112156102555782359167ffffffffffffffff8311610255576020838186019501011161025557565b9181601f840112156102555782359167ffffffffffffffff8311610255576020808501948460051b01011161025557565b90601f7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0910116810190811067ffffffffffffffff82111761134457604052565b7f4e487b71000000000000000000000000000000000000000000000000000000005f52604160045260245ffd5b67ffffffffffffffff811161134457601f017fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe01660200190565b9291926113b782611371565b916113c56040519384611303565b829481845281830111610255578281602093845f960137010152565b907fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0601f602080948051918291828752018686015e5f8582860101520116010190565b9035907fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe181360301821215610255570180359067ffffffffffffffff82116102555760200191813603831361025557565b906114be6114b573ffffffffffffffffffffffffffffffffffffffff926114af6114a8855f541696610100810190611424565b36916113ab565b9061166a565b909291926116a4565b16036114c8575f90565b600190565b3d156114f7573d906114de82611371565b916114ec6040519384611303565b82523d5f602084013e565b606090565b73ffffffffffffffffffffffffffffffffffffffff7f000000000000000000000000000000000000000000000000000000000000000016331480156115a1575b1561154357565b60646040517f08c379a000000000000000000000000000000000000000000000000000000000815260206004820152602060248201527f6163636f756e743a206e6f74204f776e6572206f7220456e747279506f696e746044820152fd5b5073ffffffffffffffffffffffffffffffffffffffff5f5416331461153c565b3d604051906020818301016040528082525f602083013e90565b73ffffffffffffffffffffffffffffffffffffffff5f541633148015611661575b1561160357565b60646040517f08c379a000000000000000000000000000000000000000000000000000000000815260206004820152600a60248201527f6f6e6c79206f776e6572000000000000000000000000000000000000000000006044820152fd5b503033146115fc565b815191906041830361169a576116939250602082015190606060408401519301515f1a9061177c565b9192909190565b50505f9160029190565b600481101561174f57806116b6575050565b600181036116e6577ff645eedf000000000000000000000000000000000000000000000000000000005f5260045ffd5b6002810361171a57507ffce698f7000000000000000000000000000000000000000000000000000000005f5260045260245ffd5b6003146117245750565b7fd78bce0c000000000000000000000000000000000000000000000000000000005f5260045260245ffd5b7f4e487b71000000000000000000000000000000000000000000000000000000005f52602160045260245ffd5b91907f7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a08411611800579160209360809260ff5f9560405194855216868401526040830152606082015282805260015afa15610e43575f5173ffffffffffffffffffffffffffffffffffffffff8116156117f657905f905f90565b505f906001905f90565b5050505f9160039190565b90611848575080511561182057805190602001fd5b7fd6bda275000000000000000000000000000000000000000000000000000000005f5260045ffd5b8151158061189b575b611859575090565b73ffffffffffffffffffffffffffffffffffffffff907f9996b315000000000000000000000000000000000000000000000000000000005f521660045260245ffd5b50803b1561185156fea2646970667358221220d37aff8d76de5b79d9a6144dc38b8c5efe3e2f3cf6c07850979839cabc14388d64736f6c634300081c0033f0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a000000000000000000000000004337084d9e255ff0702461cf8895ce9e3b5ff108
```
其中第一个32字节为salt，后面为SimpleAccountFactory的部署字节码，根据SimpleAccountFactory的构建函数，可以知道这里有一个构建参数，在整个字节码的最后，这个是solidity标准，最后一个32字节000000000000000000000000004337084d9e255ff0702461cf8895ce9e3b5ff108，是entrypoint的地址：0x4337084d9e255ff0702461cf8895ce9e3b5ff108。

在 2_deploy_SimpleAccountFactory.ts 中，部署逻辑为：
```
const entrypoint = await hre.deployments.get('EntryPoint')
await hre.deployments.deploy(
'SimpleAccountFactory', {
    from,
    args: [entrypoint.address],
    gasLimit: 6e6,
    log: true,
    deterministicDeployment: true
})
```
使用确定性部署，传入参数为entrypoint.address。这个会被框架处理，为原来SimpleAccountFactory的字节码新增一段内容，就是这个参数。

在实际运行时，部署字节码会使用CODESIZE，CODECOPY等功能，把字节码放到内存中，然后再从内存中取最后一个字节作为参数执行。
```
	"  5750a9> MSTORE 40, c0",
	"  57509d> CALLVALUE: 0",
	"  575098> JUMPI 10d, 0",
	"  575082> CODESIZE: 2453",
	"  575080> SUB 2453, 2433: 20", // 截取最后一个参数
	"  575059> ADD 20, 1f: 3f",
	"  575053> NOT 1f: ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0",
	"  575050> AND ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0, 3f: 20",
	"  57504a> ADD c0, 20: e0",
	"  57503b> SHL 40, 1: 10000000000000000",
	"  575038> SUB 10000000000000000, 1: ffffffffffffffff",
	"  575032> GT e0, ffffffffffffffff: 0",
	"  575029> LT e0, c0: 0",
	"  575026> OR 0, 0: 0",
	"  575020> JUMPI 124, 0",
	"  575013> MSTORE 40, e0",
	"  575004> CODECOPY c0, 2433, 20", // 加载最后一个32字节，也就是参数到内存
	"  574fef> ADD c0, 20: e0",
	"  574fec> SUB e0, c0: 20",
	"  574fe9> SLT 20, 20: 0",
	"  574fe3> JUMPI 10d, 0",
	"  574fd9> MLOAD c0: 4337084d9e255ff0702461cf8895ce9e3b5ff108",
	"  574fcd> SHL a0, 1: 10000000000000000000000000000000000000000",
	"  574fca> SUB 10000000000000000000000000000000000000000, 1: ffffffffffffffffffffffffffffffffffffffff",
	"  574fc4> AND 4337084d9e255ff0702461cf8895ce9e3b5ff108, ffffffffffffffffffffffffffffffffffffffff: 4337084d9e255ff0702461cf8895ce9e3b5ff108",
	"  574fb8> SUB 4337084d9e255ff0702461cf8895ce9e3b5ff108, 4337084d9e255ff0702461cf8895ce9e3b5ff108: 0",
	"  574fb2> JUMPI 10d, 0",
	"  574fa5> MLOAD 40: e0",
	"  574f99> ADD e0, 1a5a: 1b3a",
	"  574f8a> SHL 40, 1: 10000000000000000",
	"  574f87> SUB 10000000000000000, 1: ffffffffffffffff",
	"  574f81> GT 1b3a, ffffffffffffffff: 0",
	"  574f78> LT 1b3a, e0: 0",
	"  574f75> OR 0, 0: 0",
	"  574f6f> JUMPI 124, 0",
	"  574f53> CODECOPY e0, 9d9, 1a5a", // 这里代码并不是copy了全部，只copy到最后一个参数前
	"  5749fc> MSTORE 1b3a, 4337084d9e255ff0702461cf8895ce9e3b5ff108", // 但是因为SimpleAccount需要entryPoint参数，这里又直接丢到内存里了，拼在字节码后面
	"  5749f5> SUB 1b3a, e0: 1a5a",
	"  5749f2> ADD 1a5a, 20: 1a7a",
	"  5749ea> CREATE 0, // 创建SimpleAccount合约
```
对应代码如下：
```
    constructor(IEntryPoint _entryPoint) {
        accountImplementation = new SimpleAccount(_entryPoint); // 这个工厂部署后，accountImplementation就有了
        // 注意此时SimpleAccout的字节码中已经有entryPoint了，因为immutable _entryPoint声明，令字节码中的_entryPoint变量直接就是地址了
        // 所以这里的accountImplementation字节码中已经包含了entryPoint地址
        senderCreator = _entryPoint.senderCreator();
    }
```
下面是 new SimpleAccount(_entryPoint)的字节码：
```
"    557012> CALLVALUE: 0",
"    55700d> JUMPI 147, 0",
"    556ffd> CODESIZE: 1a7a",
"    556ff5> SUB 1a7a, 1a5a: 20",
"    556fec> ADD 20, 1f: 3f",
"    556fe6> NOT 1f: ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0",
"    556fe3> AND ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe0, 3f: 20",
"    556fdd> ADD c0, 20: e0",
"    556fce> SHL 40, 1: 10000000000000000",
"    556fcb> SUB 10000000000000000, 1: ffffffffffffffff",
"    556fc5> GT e0, ffffffffffffffff: 0",
"    556fbc> LT e0, c0: 0",
"    556fb9> OR 0, 0: 0",
"    556fb3> JUMPI 14b, 0",
"    556f97> MSTORE 40, e0",
"    556f88> CODECOPY c0, 1a5a, 20",
"    556f73> ADD c0, 20: e0",
"    556f70> SUB e0, c0: 20",
"    556f6d> SLT 20, 20: 0",
"    556f67> JUMPI 147, 0",
"    556f5d> MLOAD c0: 4337084d9e255ff0702461cf8895ce9e3b5ff108", // 依然是取最后的参数
"    556f51> SHL a0, 1: 10000000000000000000000000000000000000000",
"    556f4e> SUB 10000000000000000000000000000000000000000, 1: ffffffffffffffffffffffffffffffffffffffff",
"    556f48> AND 4337084d9e255ff0702461cf8895ce9e3b5ff108, ffffffffffffffffffffffffffffffffffffffff: 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    556f42> SUB 4337084d9e255ff0702461cf8895ce9e3b5ff108, 4337084d9e255ff0702461cf8895ce9e3b5ff108: 0",
"    556f3c> JUMPI 147, 0",
"    556f32> ADDRESS: 28426d752372d68d34340bd94390950dce3c9ec3",
"    556f2d> MSTORE 80, 28426d752372d68d34340bd94390950dce3c9ec3",
"    556f27> MSTORE a0, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    556f22> MLOAD 0: 0",
"    556f17> CODECOPY 0, 1a3a, 20",
"    556f0f> MLOAD 0: f0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00",
"    556f07> MSTORE 0, 0",
"    556f04> SLOAD f0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00: 0",
"    5566c7> SHR 40, 0: 0",
"    5566c4> AND 0, ff: 0",
"    5566be> JUMPI 138, 0",
"    5566ab> SHL 40, 1: 10000000000000000",
"    5566a8> SUB 10000000000000000, 2: fffffffffffffffe",
"    5566a5> NOT fffffffffffffffe: ffffffffffffffffffffffffffffffffffffffffffffffff0000000000000001",
"    556699> SHL 40, 1: 10000000000000000",
"    556696> SUB 10000000000000000, 1: ffffffffffffffff",
"    556690> AND 0, ffffffffffffffff: 0",
"    55668d> ADD 0, ffffffffffffffffffffffffffffffffffffffffffffffff0000000000000001: ffffffffffffffffffffffffffffffffffffffffffffffff0000000000000001",
"    556687> JUMPI e2, ffffffffffffffffffffffffffffffffffffffffffffffff0000000000000001",
"    556673> SHL 40, 1: 10000000000000000",
"    556670> SUB 10000000000000000, 1: ffffffffffffffff",
"    55666d> NOT ffffffffffffffff: ffffffffffffffffffffffffffffffffffffffffffffffff0000000000000000",
"    55666a> AND ffffffffffffffffffffffffffffffffffffffffffffffff0000000000000000, 0: 0",
"    55665e> SHL 40, 1: 10000000000000000",
"    55665b> SUB 10000000000000000, 1: ffffffffffffffff",
"    556652> OR ffffffffffffffff, 0: ffffffffffffffff",
"    55664d> MLOAD 0: 0",
"    556642> CODECOPY 0, 1a3a, 20",
"    55663a> MLOAD 0: f0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00",
"    556632> MSTORE 0, 0",
"    55662f> SSTORE f0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00, ffffffffffffffff",
"    55180c> MLOAD 40: e0",
"    551803> MSTORE e0, ffffffffffffffff",
"    5517f1> LOG1 0x000000000000000000000000000000000000000000000000ffffffffffffffff, c7f505b2f371ae2175ee4913f4499e1f2633a7b5936321eed1cdaeb6115181d2",
"    5513f2> MLOAD 40: e0",
"    5513e0> CODECOPY e0, 160, 18da",
"    550ee1> MLOAD 80: 28426d752372d68d34340bd94390950dce3c9ec3",
"    550ed2> ADD 8c4, e0: 9a4",
"    550ecf> MSTORE 9a4, 28426d752372d68d34340bd94390950dce3c9ec3",
"    550ec9> ADD 9b8, e0: a98",
"    550ec6> MSTORE a98, 28426d752372d68d34340bd94390950dce3c9ec3",
"    550ec0> MLOAD a0: 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550eb1> ADD 1f0, e0: 2d0",
"    550eae> MSTORE 2d0, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550ea2> ADD 3a7, e0: 487",
"    550e9f> MSTORE 487, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e93> ADD 596, e0: 676",
"    550e90> MSTORE 676, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e84> ADD 786, e0: 866",
"    550e81> MSTORE 866, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e75> ADD cf5, e0: dd5",
"    550e72> MSTORE dd5, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e66> ADD dca, e0: eaa",
"    550e63> MSTORE eaa, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e57> ADD 1026, e0: 1106",
"    550e54> MSTORE 1106, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e4e> ADD 1513, e0: 15f3",
"    550e4b> MSTORE 15f3, 4337084d9e255ff0702461cf8895ce9e3b5ff108",
"    550e48> RETURN 
```
对应代码如下：
```
constructor(IEntryPoint anEntryPoint) {
    _entryPoint = anEntryPoint;
    _disableInitializers();
}
```
这里有一个很关键的点要研究，对于 IEntryPoint private immutable _entryPoint; 这种声明，之前了解到是不占用storage的，也就是说直接写入到代码中了，类似与其他语言常量。那么其实现原理是什么呢？我们从上面字节吗执行可以看到，有很多地方执行了MSTORE 15f3, 4337084d9e255ff0702461cf8895ce9e3b5ff108，也就是说先把原来字节码加载到内存中，然后使用字节码把内存位置修改为构建参数值，这样就完成了字节码中直接是常量的效果。另外发现，这里还有一个地址被经常这么处理，也就是当前合约地址：28426d752372d68d34340bd94390950dce3c9ec3 。这个值也有修改到字节码里的行为，那这个是干什么用的呢？

如果是修改到字节码中，则要注意一个情况，当这个合约被当做代理实现合约时，执行时如果遇到这个逻辑，如果是用address(this)，动态执行时取到的是实际合约，但这里写死到字节码里可能会判别为代理合约。

同时在原始字节码中，这个被填充的位置是被全0占用的，可以认为全0是占位符。

对于上面的当前合约地址，我们找下部署好的 0x28426d752372d68d34340bd94390950dce3c9ec3 合约，看下他的字节码。https://app.dedaub.com/decompile?md5=3844edd59cf532af8866774d295a0e2f


最后发现是：
```
abstract contract UUPSUpgradeable is IERC1822Proxiable {
    /// @custom:oz-upgrades-unsafe-allow state-variable-immutable
    address private immutable __self = address(this); // 这个变量
```

# RLP编码补充

RLP（Recursive Length Prefix）编码是以太坊用于序列化数据的标准格式（EIP-778定义），它对整数（包括数字0）的编码规则非常明确。

RLP对整数的编码规则（针对非负整数）

如果整数值为0：编码为单个字节 0x80。
为什么是0x80？规则中，空字节序列（empty bytes）编码为0x80，而整数0被特殊对待，等同于空序列的编码。

如果整数在1 到 127之间（单字节能表示，且最高位不为1）：直接编码为该字节值本身（例如，1 → 0x01，127 → 0x7f）。
如果整数在128 到 255：前缀字节 0x81（表示长度1），后跟该字节值（例如，128 → 0x8180）。
更大整数：如果值 > 55字节长度，则用前缀0xb8 + 长度字节 + 值字节；否则0x80 + 长度 + 值字节（长度不包括前缀）。

# 字节码补充

CODESIZE和CODECOPY字节码：这个表示取当前运行环境的字节码，合约部署时是合约部署字节码，部署完成之后是当前合约字节码。一般来说我们判断是否是在构造函数中，用的是EXTCODESIZE，传入合约地址取size，在构造过程中由于字段还没有写入合约的code字段，所以取到是0。

# eip7702之后code长度

EIP-7702 引入了一种机制，允许 EOA（Externally Owned Account）通过新交易类型（0x04）设置一个委托（delegation），本质上是将 EOA 的代码设置为一个特殊的委托指示器（0xef0100 加上 authority 地址），从而实现代理执行。
代理地址信息存储位置

在交易层面：代理地址（即 authority 地址）最初包含在交易的 authorization_list 字段中，这是一个授权元组列表，每个元组包括 chain_id、address（即代理地址）、nonce 等信息，并通过签名验证。
在账户状态层面：一旦交易执行并验证通过，EOA 的 code 字段会被永久设置为委托指示器（0xef0100 || authority_address），这是一个 23 字节的固定值。这个 code 字段位于 EOA 的账户状态中（state trie 中的 code 槽）。这不是临时设置，而是永久的，除非后续通过另一笔交易（如设置为空代码）来清除它。即使交易回滚，已处理的委托也不会回滚。

## msg.sender.code.length 的行为
如果 EOA 已设置了这种委托：

msg.sender 仍然是 EOA 的地址。
但 EOA 的 code 现在是那个 23 字节的委托指示器。
因此，在 Solidity 中，msg.sender.code.length 会返回 非 0，具体是 23（委托指示器的长度），而不是 0，也不是代理地址实际代码的长度。
额外说明：在实际执行时，EVM 会根据这个指示器加载并执行代理地址的代码（在 EOA 的上下文中）。如果你想获取代理代码的实际长度，需要通过其他方式（如 EXTCODESIZE on authority address）来检查，而不是直接用 msg.sender.code.length。

如使用请求：
```
{
    "jsonrpc": "2.0",
    "method": "eth_getCode",
    "params": [
        "0x5c319c8E6C0530fb86C993bd6D2AAc75a057512F", "latest"
    ],
    "id": 0
}
```
获得的结果是：
```
{
    "jsonrpc": "2.0",
    "id": 0,
    "result": "0xef0100cc0c946eecf01a4bc76bc333ea74ceb04756f17b" // 前面固定前缀ef0100，后面是地址
}
```

# 4437 EntryPoint调用流程

## 整体调用流程

整个执行过程：
1. 由Bundler执行handleOps方法，把打包的PackedUserOperation批量提交到链上(一般一段时间打包提交一次)，还有一个参数是beneficiary，这个用于接受本次交易的手续费
2. 执行校验阶段，循环校验所有的PackedUserOperation(_iterateValidationPhase)
	3. 执行prepayment校验 _validatePrepayment
		4. 计算几个阶段的提前扣款金额，求和后乘以maxFeePerGas，得到gas费用(单位eth)prefund，保存到userOp中后续使用(_getRequiredPrefund)
			- preVerificationGas(这个是在_validatePrepayment前，需要用到的gas，没有通过链上计算，只是需要请求时传入，也不会通过调用传入(这里为什么不通过链上计算?是因为除了链上操作之外，一个tx还有一些固定的成本，所以这个需要在模拟阶段验证))
			- verificationGasLimit(这个是_validatePrepayment开始到执行完sender的validate之后消耗的gas限制，这个主要是方法级的限制，同时在调用创建账户时，初始化7702方法时以及账户的validateUserOp时，都使用这个limit。)
			- paymasterVerificationGasLimit(这个用在verificationGasLimit后，调用paymaster验证方法时用到的limit)
			- callGasLimit(执行方法调用时的gaslimit)
			- paymasterPostOpGasLimit(执行paymaster的postOp方法时传入的gasLimit)
		5. _validateAccountPrepayment校验是否满足prepayment条件，即账户是否有足够的deposite支付prefund。
			6. _createSenderIfNeeded 原始请求中的sender是当前EOA账户绑定的simpleAccount账户，这里根据initCode和sender执行逻辑，具体可以看注释。如果sender没有代码，则根据initCode创建sender同时要求返回的地址和sender相同。
			7. 检查用户账户质押的balance是否够prefund，如果不够，则计算一个missingAccountFunds，传给后面_callValidateUserOp方法
			8. _callValidateUserOp执行IAccount的validateUserOp方法，在validateUserOp方法中有_payPrefund支付prefund，从用户account支付到entrypoint，此时会增加account的deposit。
		9. _validateAndUpdateNonce 增加sender在entrypoint中的nonce
		10. _validatePaymasterPrepayment 验证paymaster，这一步使用paymasterVerificationGasLimit。这个方法执行完，计算gas使用情况并验证不超过limit。同时这一步会从paymaster的deposit中扣款作为手续费。如果不够直接revert。
		11. 把_validatePrepayment使用的gas计算出来，再加上preVerificationGas，得到preOpGas，也就是实际op之前用到的gas
	12. 执行账户校验和paymaster校验 _validateAccountAndPaymasterValidationData，对他们两个返回数据做结果验证，只有都通过且没有超时才能继续。
		这里其实有个问题，超时怎么算呢？首先应该有account合约来返回开始和结束区间，但account合约接受的原始参数里没有开始和结束时间，所以这里只能链上计算。要么提前设置好区间，要么动态根据当前时间计算。
		不过这里我问ai得出来一个结论，account还是可以动态获取区间的，只不过bundler的后台逻辑会先用simulateValidation模拟链上操作，模拟过程中得到开始和结束时间，会在结束时间前提交到链上。但我对这个结论存疑，待研究。
		果然是不对的，问了grok结论如下：
		一. 可以在合约内写死时间区间，但这个不满足我们的需求
		二. 可以把时间区间放到签名内，缩短签名长度，放入两个区间，因为签名和获取都是在自己的合约内，所以这个是可以做到的。
		三. 多次事务：基于 session key 的临时授权（高级）。用户先签一个 session（带 validAfter/validUntil、权限范围）。后续 UserOp 用 session key 签名。在 validateUserOp 里查 session 的过期时间 → 打包返回。
13. 循环校验所有的op后，emit BeforeExecution()，这个是标记，用于模拟时找到哪里算校验完成了。主要是校验阶段要限制字节码的执行，但是执行阶段就不用限制了。
14. 循环所有的op，开始执行_executeUserOp，这里才开始用户真正的操作
	15. 组装好参数后(根据原始calldata，分为两种情况，一种是IAccountExecute.executeUserOp，此时传递参数为完整的userOp，还有一种就是直接calldata，这个calldata右调用者封装为execute方法调用，最终调account)，开始使用call命令调本合约的innerHandleOp，主要是为了开一个新的调用上下文
		16. innerHandleOp是发生account真实调用的地方，一般是调用account的exec方法，不过也不一定，主要看客户端签名时的calldata，里面决定了调用数据，传入的gaslimit是callGasLimit。执行最后根据是否执行成功，把之后调用_postExecution方法的第一个参数设置为opReverted或者opSucceeded。再记录下到目前为止真实消耗的gas:actualGas。是本次call调用的gas消耗加上preOpGas。
		17. 执行完成后，调用_postExecution方法，传入mode(是否成功), opInfo(原始信息), context(paymaster的context), actualGas(真实消耗gas)
	18. 如果innerHandleOp成功，则直接返回，因为该做的事情都做了。如果返回false，此时要判断失败原因。
		如果失败原因是INNER_OUT_OF_GAS，则revert，gas不够了。
		如果是INNER_REVERT_LOW_PREFUND，此时该事务还是能成功，但用户的执行是失败的(在哪个调用栈revert就清理掉那个栈的修改，如果最上级revert，整体事务的修改都无效。)，最后把用户本次五个limit加起来，乘以gasprice之后得到的prefund全部扣除，作为惩罚，即你传的gaslimit不对，那就让你执行失败，同时事务成功，还要扣掉你的prefund。
		其他情况取到返回失败的原因，一般在返回数据里，再执行_postExecution(IPaymaster.PostOpMode.postOpReverted，正常是在innerHandleOp里执行_postExecution，但因为上面在执行_postExecution前revert了，所以需要在这里异常的时候执行。
	19. _postExecution逻辑，这里主要执行用户的gas退费，之前prefund很可能超过实际使用，这里要退给用户。同时还需要执行paymasterPostOp。
		20. 惩罚策略：如果用户的executionGasUsed比传入的callGasLimit小的多，则扣除一定比例的超出的gas作为惩罚费用。
		21. 执行paymaster的postOp方法，通知paymaster用户操作执行完成了(只有当不是IPaymaster.PostOpMode.postOpReverted时才执行，如果是这个则说明在innerHandleOp时发生不明原因错误，此时innerHandleOp整个回滚了，所以不需要执行paymaster的postOp方法)。传入的limit是paymasterPostOpGasLimit。
		22. 惩罚策略：如果实际消耗的paymasterPostOpGas远少于paymasterPostOpGasLimit，则执行惩罚策略，扣除一部分。
		23. 开始退费，首先判断prefund是否小于实际消耗actualGasCost，如果小于，则需要失败。如果mode是postOpReverted，则表示前面已经执行失败了，设置actualGasCost为prefund，直接把他消耗完。然后触发两个时间结束。这个事务不会失败(其实这里有点小问题，如果我的prefund很小，然后我又让实际执行失败了，那此时就等于额外消耗了bundler的费用。所以在模拟阶段bundler就会拿到这个信息，直接拒绝执行)。如果模式不是postOpReverted，说明用户操作执行成功了，但这会消耗我们bundler的gas，所以我们要直接revert，原因为INNER_REVERT_LOW_PREFUND，这就是上面_executeUserOp里判断的原因，如果是这个原因会发出事件，主要是让bundler模拟时知道，事务最终还是会成功。
			如果大于等于，则用所有limit加起来计算的gasfee:prefund减去实际消耗的gasfee(要加上惩罚内容)，得到退费金额，如果有paymaster则退给paymaster(增加paymaster的deposite)，如果没有paymaster，则退给sender，也就是用户绑定的链上合约Account。同样也是通过增加deposit的方式。
			_postExecution最终返回的是实际消耗的gasfee。
24. 最终执行完成所有op，然后执行_compensate，把本次实际消耗的gasfee(从用户sender扣除的gasfee)，beneficiary收益账户，这个一般是bundler自己，这样可以保证bundler收支平衡。

## aggregator的说明与流程

在 ERC-4337（Account Abstraction）的 **EntryPoint** 合约中，确实存在两个处理 UserOperation 批次的函数：

- `handleOps(UserOperation[] calldata ops, address payable beneficiary)`：用于普通（非聚合）签名的情况。
- `handleAggregatedOps(UserOpsPerAggregator[] calldata opsPerAggregator, address payable beneficiary)`：用于带有**签名聚合**（signature aggregation）的场景。

### Aggregator 的核心作用
**Aggregator**（也叫 Aggregator contract 或 Authorizer）是一个可选的智能合约实体，它允许**多个 UserOperation 共享同一个签名验证过程**，而不是每个 UserOp 单独验证签名。

- 正常情况下（无 aggregator）：每个 UserOp 的签名由其 sender（account 合约）的 `validateUserOp` 函数单独验证 → 签名数据重复上链 → calldata 成本高，尤其是批量操作时。
- 使用 aggregator：多个 UserOp 可以用**同一个聚合签名**（aggregated signature）来一次性验证 → **节省 calldata gas**，提高批量效率和 scalability。

这特别适用于：
- **BLS 签名**（Boneh–Lynn–Shacham）等支持原生聚合的方案（一个聚合签名验证多个独立消息）。
- 其他自定义聚合逻辑（比如多签、session key 聚合、设备绑定签名等）。
- Rollup / L2 场景：减少 calldata 开销（因为 L2 经常把数据 post 到 L1）。

### Aggregator 如何工作（流程）
1. **Account 合约声明支持 aggregator**  
   在 `validateUserOp` 返回的 `validationData` 中，**aggregator/authorizer** 字段（最低 160 bit）如果不是 0 或 1，而是**一个合约地址**，就表示这个 UserOp 委托给了这个 aggregator 来验证签名。  
   - 0：签名有效（无聚合）。
   - 1：签名失败。
   - 其他地址：这个 aggregator 负责聚合验证。

2. **Bundler（打包者）离线处理**  
   - Bundler 先对每个 UserOp 调用 `validateUserOp`（模拟），拿到 aggregator 地址。
   - 把相同 aggregator 的 UserOp 分组。
   - 对每组调用 aggregator 的 `aggregateSignatures(UserOperation[] calldata userOps)` → 生成一个**聚合签名**（aggregated signature）。
   - Bundler 用这个聚合签名替换每个 UserOp 的 signature 字段（或部分字段）。

3. **EntryPoint on-chain 执行**（handleAggregatedOps）  
   - 输入是 `UserOpsPerAggregator[]`（按 aggregator 分组的 UserOp 数组 + aggregator 地址 + 聚合签名）。
   - 对于每个分组：
     - 先调用 aggregator 的 `validateSignatures(PackedUserOperation[] calldata userOps, bytes calldata signature)` → 一次性验证整个组的聚合签名是否有效。
     - 如果通过，再逐个执行该组 UserOp 的 `validateUserOp`（但跳过签名检查，或只做其他逻辑）。
     - 然后执行预付检查、paymaster 验证、实际 call 等。
   - 如果聚合验证失败，整个组（或 bundle）会 revert，bundler 会被惩罚（throttled/staked aggregator 机制）。

### 为什么需要 handleAggregatedOps（而不是全用 handleOps）
- `handleOps` 只支持非聚合（每个 UserOp 独立签名验证）。
- `handleAggregatedOps` 专门处理聚合分组，能调用 aggregator 的 `validateSignatures` 来批量验证 → 显著降低 on-chain gas（尤其是签名验证部分）。
- Bundler 如果 bundle 里有聚合 UserOp，就必须用 `handleAggregatedOps` 调用 EntryPoint。

### 实际例子
- **BLS Aggregator**（参考实现）：多个 UserOp 用 BLS 签名，bundler off-chain 聚合所有签名成一个，on-chain 只验证一次 BLS 聚合签名 → calldata 节省 50-90%（取决于签名数）。
- **Session key / 多设备登录**：多个操作共享 session 签名聚合。
- **多签钱包**：聚合多个签名者确认。

### 总结对比

| 特性               | handleOps（普通）              | handleAggregatedOps（聚合）                  |
|--------------------|--------------------------------|---------------------------------------------|
| 签名验证方式       | 每个 UserOp 单独在 validateUserOp | 整组 UserOp 一次性在 aggregator.validateSignatures |
| Calldata 效率      | 每个签名独立上链               | 只上一个聚合签名 + 分组结构                 |
| Gas 节省           | 基准                           | 高（尤其是 >5-10 个 op 时）                 |
| 使用场景           | 简单账户、ECDSA 等             | BLS、多签、session key、批量 dApp 操作      |
| Bundler 额外工作   | 无                             | off-chain 聚合签名                          |

**Aggregator 是 ERC-4337 设计中为“未来扩展”和“gas 优化”预留的机制**，目前实际使用率不高（因为 BLS 等方案还在成熟），但它是实现更高效 AA（尤其是 L2 和批量场景）的关键一环。2024-2025 年后，EIP-7766 等扩展提案进一步强化了 aggregator 的标准化和 off-chain/on-chain 协作。

如果你想看具体代码实现（比如 BLS 示例 aggregator）或如何在自己的 account 合约里支持 aggregator，随时告诉我！

## aggregator的安全性

通过aggregator后，account自己可以不验证签名，而是把签名校验委托给其他合约，委托的目标合约就是自己写入的合约，也就是自己数据签名校验是交给自己信任的合约的，所以这里面还是可控的，自己可以决定如何验证签名以及如何签名，用户需要自己去做签名逻辑。

## 关于deposit和stake

正常来说，用户执行过程中操作的都是deposit，并没有操作stake。那stake是什么情况用的呢？

stake是押金，这个押金要添加进来一段时间后才能取出来。那么当entrypoint执行时模拟过程我们就取出来押金，判断所有相关地址押金是否足够，如果没有一定量的押金，不允许他做处理。

**EntryPoint** 继承自 **StakeManager**，这是 ERC-4337 设计的核心部分。**StakeManager** 管理两种不同的资金类型：

- **deposit**（存款）：用于实际支付 UserOperation 的 gas 费用（可以是 sender 账户自己存，也可以是 paymaster 存）。
- **stake**（质押/锁定资金）：**locked** 的资金，有 **unstakeDelay**（解锁延迟，通常几天到几周）。

你观察到实际操作中只有 `depositTo`、`addDeposit`、`withdrawDepositTo` 等 deposit 相关逻辑，而 stake 逻辑（如 `addStake`、`unlockStake`、`withdrawStake`）看起来很少被调用，这是因为 **stake 主要针对“全局实体”（global entities）**，而 **deposit 是 sender/paymaster 日常使用的**。

### stake 的具体用途
stake 不是用来付 gas 的，而是作为**经济惩罚和防 DoS/女巫攻击**的机制。EntryPoint 通过 stake 来实现 **reputation system**（声誉系统）和 **throttling/banning**（限速/封禁）。

| 实体类型       | 是否必须 stake | stake 用途                                                                 | 典型 unstakeDelay | 常见实现 |
|----------------|----------------|----------------------------------------------------------------------------|-------------------|----------|
| **普通 sender** (smart account) | 不必须        | 可选（如果 sender 想批量操作或访问共享存储）                               | —                 | 很少用   |
| **Paymaster**  | 必须（如果访问全局存储） | 防 griefing（恶意 UserOp 导致 paymaster 被惩罚）、防 DoS、强制声誉绑定     | 几天～几周        | 几乎所有生产级 paymaster 都要 stake |
| **Aggregator** (签名聚合器) | 必须（如果访问全局存储） | 同 paymaster，防止聚合器作恶或批量无效签名                                 | 同上              | BLS aggregator 等 |
| **Factory**    | 必须（如果访问全局存储） | 防止工厂批量部署恶意账户                                                   | 同上              | 部分工厂 stake |

### 为什么 stake 这么重要（reputation & throttling 机制）
ERC-4337 的 alt-mempool 是去中心化的，bundler 自己承担 gas 风险（先垫付，再从 deposit 扣回）。为了防止 bundler 被恶意 UserOp 拖垮，EntryPoint 引入 **reputation scoring**：

1. bundler 在模拟阶段（simulateValidation）调用 `validateUserOp` / `validatePaymasterUserOp`。
2. 如果失败次数太多（或 revert），EntryPoint 会把对应实体（paymaster / aggregator / factory）标记为 **throttled**（限速）或 **banned**（封禁）。
3. **只有 staked 的实体** 才能：
   - 访问全局存储（global storage，如 ERC-20 余额检查、mapping 等）
   - 避免被快速封禁（stake 作为经济抵押，作恶成本高）
   - 提高 reputation 权重（bundler 更愿意打包高 stake 的 paymaster）

如果 paymaster 不 stake：
- 只能使用“无状态”验证（不读写全局存储）
- 很容易被 reputation 系统惩罚（一堆失败 UserOp 就限速/禁）

### 实际调用 stake 的场景（代码层面）
- Paymaster 合约通常在构造函数或初始化时调用 `addStake(unstakeDelay)`（`msg.sender` 是 paymaster 自己）。
- 示例（参考 BasePaymaster 或 TokenPaymaster）：
  ```solidity
  function addStake(uint32 unstakeDelaySec) external {
      entryPoint.addStake(unstakeDelaySec);
  }
  ```
- bundler 在打包前会检查 paymaster 的 stake 状态（通过 `getStakeInfo` 或模拟）。
- stake 一旦添加，就锁定 `unstakeDelay` 时间（期间不能动），之后才能 `unlockStake` → `withdrawStake`。

### 总结对比 deposit vs stake

| 方面           | Deposit (存款)                          | Stake (质押)                               |
|----------------|-----------------------------------------|--------------------------------------------|
| 主要用途       | 支付 gas（sender / paymaster 实际扣费） | 经济抵押 + 声誉绑定（防作恶）              |
| 是否可随时取   | 是（withdrawDepositTo）                 | 否（需 unlockStake + 等待 unstakeDelay）   |
| 必须方         | sender/paymaster（有 UserOp 时）        | paymaster/aggregator/factory（全局存储时） |
| 日常操作       | 频繁（depositTo、withdraw）             | 很少（部署/升级 paymaster 时一次）         |
| 惩罚机制       | 无（只扣余额）                          | 有（reputation 低 → 限速/封禁）            |

简单说：**deposit 是“钱包余额”，stake 是“押金”**。  
你看到只有 deposit 逻辑很正常，因为那是日常 gas 支付；stake 是“安全保障金”，主要给 paymaster 等“全局服务”用，防止它们作恶或被滥用。

如果你在看具体版本的 EntryPoint 代码（v0.6 / v0.7），或某个 paymaster 的实现，想确认 stake 调用位置，也可以贴片段，我可以帮你分析！（当前 2026 年，v0.7+ 版本 reputation 规则已更严格，stake 门槛更高。）

## bundler的实现

这些都是在链下实现的，相关开源实现参考：https://github.com/eth-infinitism/bundler

其中包括了stake验证，以及各种访问验证，如paymaster等不允许访问全局存储的限制逻辑，以及和EntryPointSimulations交互的细节，可以看一下。

# 关于EntryPointSimulations的模拟执行和UserOp.ts中的eth_call特殊参数(debug_traceCall有可能也支持，要看具体的api提供方)


```
const stateOverride = { // 整体是个kv结构，key是地址，value是要覆盖的内容，除了code还有很多可以覆盖：https://geth.ethereum.org/docs/interacting-with-geth/rpc/objects#state-override-set
    [entryPointAddress]: {
      code: EntryPointSimulationsJson.deployedBytecode
    }
  }
const simulationResult = await ethers.provider.send('eth_call', [tx, 'latest', stateOverride])
// state: 覆盖整个存储映射
// stateDiff: 覆盖单个存储槽
```

文档地址：https://www.quicknode.com/docs/ethereum/eth_call?referrer=grok.com

是的，这个操作**是可以生效的**，而且这是 ERC-4337 bundler 在实现 off-chain `simulateValidation` 时最常见、最标准的做法之一。

### 为什么需要这样做？核心原因

在 **真实链上** 的 EntryPoint 地址（例如 0x5FF137D4... 或 0x0000000071727De22E5E9d8BAf0edE4...）部署的是 **正式的 EntryPoint 合约**（没有 `simulateValidation` 方法）。

但在 **off-chain 模拟** 时，bundler 需要调用 **EntryPointSimulations** 版本的合约（这个版本额外实现了 `simulateValidation`、`simulateHandleOp` 等模拟专用方法），这些方法在正式 EntryPoint 里是不存在的。

所以 bundler 需要在模拟的 `eth_call` 中**临时把 EntryPoint 地址的 code 替换成 EntryPointSimulations 的 bytecode**，这样才能调用到那些模拟方法。

```typescript
const stateOverride = {
  [entryPointAddress]: {
    code: EntryPointSimulationsJson.deployedBytecode
  }
}
```

这正是 **stateOverride** 的典型用法：  
在这次 `eth_call` 的虚拟状态中，**把 entryPointAddress 的 code 覆盖成 EntryPointSimulations 的已部署字节码**。

### 这个操作在 eth_call 中是如何生效的？

现代 Ethereum 节点（geth、erigon、reth、besu 等）从 2022 年左右开始都支持了 **eth_call 的第三个参数 stateOverride**（也叫 state diff / state override）。

格式就是你写的这样：

```json
{
  "to": "...",
  "data": "...",
  ...
}
"latest"
{
  "0x5FF137D4...": {
    "code": "0x6080604052..."   // EntryPointSimulations 的 deployedBytecode
    // 也可以 override balance, nonce, storage 等
  }
}
```

节点在执行这次 `eth_call` 时，会在**临时状态快照**中应用这个 override：
- 把指定地址的 code 替换成你提供的字节码
- 执行 call
- 结束后丢弃所有修改，不影响真实链上状态

所以：
- 节点看到 `to == entryPointAddress`
- 但 code 被临时替换成了 EntryPointSimulations 的 code
- 于是就能执行 `simulateValidation` 方法了（因为这个方法只存在于 Simulations 版本里）

### 常见的完整模拟调用示例（bundler 视角）

```typescript
const simulationTx = {
  from: BUNDLER_ADDRESS,           // 通常用一个 dummy bundler 地址
  to: entryPointAddress,
  data: entryPointSimulationsInterface.encodeFunctionData("simulateValidation", [
    userOperation,
    entryPointAddress,             // 通常传自己
    0                              // 出入金追踪或其他参数
  ]),
  gas: "0x" + (5_000_000).toString(16)  // 给足够 gas
};

const stateOverride = {
  [entryPointAddress]: {
    code: EntryPointSimulationsJson.deployedBytecode
    // 有时还会 override 一些 storage，比如 stake/deposit 信息
    // storage: { "0x...": "0x..." }
  },
  // 有时还会 override sender / paymaster / factory 的 code（如果模拟创建账户）
};

const result = await provider.send("eth_call", [
  simulationTx,
  "latest",
  stateOverride
]);
```

### 注意事项（可能出错的地方）

1. **字节码必须正确**  
   `EntryPointSimulationsJson.deployedBytecode` 必须是**已编译且部署过的** EntryPointSimulations 的 runtime bytecode（不是 creation bytecode）。

2. **节点支持**  
   必须是支持 stateOverride 的节点（geth ≥ v1.10.8、erigon ≥ v2.30、Alchemy/Infura 等主流 RPC 提供商基本都支持）。

3. **版本匹配**  
   你用的 `EntryPointSimulations` 字节码必须和链上 EntryPoint 的 **ABI / storage layout** 兼容（通常 v0.6 / v0.7 版本分开部署）。

4. **其他 override**  
   有时还需要 override sender/paymaster 的 code（如果它们还没部署）或 stake 信息（模拟 reputation）。

### 总结

**是的，完全可以生效**，而且是目前 ERC-4337 bundler（包括官方参考 bundler、Stackup、Silius、Biconomy bundler 等）实现 `simulateValidation` 的标准做法。

这个技巧的核心就是利用 `eth_call` 的 stateOverride 能力，在不修改链上状态的前提下，**临时把 EntryPoint 地址“变成” EntryPointSimulations**，从而调用到模拟专用方法。

如果你在自己写 bundler 或调试时遇到 revert / 返回值不对，把 `deployedBytecode` 的来源、EntryPoint 版本、RPC 节点类型贴出来，我可以帮你进一步排查。

# bundler验证方案

bundler的链下验证，原理和我之前用的一样，使用debug_traceCall获取执行的字节码，代码在：eth-infinitism/bundler的packages/validation-manager/src/ValidationManager.ts:263
```
let tracer
if (!this.usingErc7562NativeTracer()) {
    tracer = bundlerCollectorTracer
}
const tracerResult = await debug_traceCall(provider, {
    from: AddressZero,
    to: this.entryPoint.address,
    data: handleOpsData,
    gasLimit: simulationGas,
    authorizationList: userOp.eip7702Auth == null ? null : [userOp.eip7702Auth]
} as any, {
    tracer,
    stateOverrides: stateOverride
},
this.providerForTracer
)
```
这里用到了自定义tracler和stateOverride.

我们看下bundlerCollectorTracer内容：
```
export function bundlerCollectorTracer (): BundlerCollectorTracer {
  return {
    callsFromEntryPoint: [],
    currentLevel: null as any,
    keccak: [],
    calls: [],
    logs: [],
    debug: [],
    lastOp: '',
    lastThreeOpcodes: [],
    // event sent after all validations are done: keccak("BeforeExecution()")
    stopCollectingTopic: 'bb47ee3e183a558b1a2ff0874b079f3fc5478b7454eacf2bfc5af2ff5878f972',
    stopCollecting: false,
    topLevelCallCounter: 0,

    fault (log: LogStep, _db: LogDb): void {
      this.debug.push('fault depth=', log.getDepth(), ' gas=', log.getGas(), ' cost=', log.getCost(), ' err=', log.getError())
    },

    result (_ctx: LogContext, _db: LogDb): BundlerTracerResult {
      return {
        callsFromEntryPoint: this.callsFromEntryPoint,
        keccak: this.keccak,
        logs: this.logs,
        calls: this.calls,
        debug: this.debug // for internal debugging.
      }
    },

    enter (frame: LogCallFrame): void {
      if (this.stopCollecting) {
        return
      }
      // this.debug.push('enter gas=', frame.getGas(), ' type=', frame.getType(), ' to=', toHex(frame.getTo()), ' in=', toHex(frame.getInput()).slice(0, 500))
      this.calls.push({
        type: frame.getType(),
        from: toHex(frame.getFrom()),
        to: toHex(frame.getTo()),
        method: toHex(frame.getInput()).slice(0, 10),
        gas: frame.getGas(),
        value: frame.getValue()
      })
    },
    exit (frame: LogFrameResult): void {
      if (this.stopCollecting) {
        return
      }
      this.calls.push({
        type: frame.getError() != null ? 'REVERT' : 'RETURN',
        gasUsed: frame.getGasUsed(),
        data: toHex(frame.getOutput()).slice(0, 4000)
      })
    },

    // increment the "key" in the list. if the key is not defined yet, then set it to "1"
    countSlot (list: { [key: string]: number | undefined }, key: any) {
      list[key] = (list[key] ?? 0) + 1
    },
    step (log: LogStep, db: LogDb): any {
      if (this.stopCollecting) {
        return
      }
      const opcode = log.op.toString()

      const stackSize = log.stack.length()
      const stackTop3 = []
      for (let i = 0; i < 3 && i < stackSize; i++) {
        stackTop3.push(log.stack.peek(i))
      }
      this.lastThreeOpcodes.push({ opcode, stackTop3 })
      if (this.lastThreeOpcodes.length > 3) {
        this.lastThreeOpcodes.shift()
      }
      // this.debug.push(this.lastOp + '-' + opcode + '-' + log.getDepth() + '-' + log.getGas() + '-' + log.getCost())
      if (log.getGas() < log.getCost() || (
        // special rule for SSTORE with gas metering
        opcode === 'SSTORE' && log.getGas() < 2300)
      ) {
        this.currentLevel.oog = true
      }

      if (opcode === 'REVERT' || opcode === 'RETURN') {
        if (log.getDepth() === 1) {
          // exit() is not called on top-level return/revent, so we reconstruct it
          // from opcode
          const ofs = parseInt(log.stack.peek(0).toString())
          const len = parseInt(log.stack.peek(1).toString())
          const data = toHex(log.memory.slice(ofs, ofs + len)).slice(0, 4000)
          // this.debug.push(opcode + ' ' + data)
          this.calls.push({
            type: opcode,
            gasUsed: 0,
            data
          })
        }
        // NOTE: flushing all history after RETURN
        this.lastThreeOpcodes = []
      }

      if (
        this.currentLevel != null &&
        // TODO: This is a hardcoded address of SenderCreator immutable member in EntryPoint. Any change in EntryPoint's code
        //  requires a change of this address
        this.currentLevel.topLevelTargetAddress.toLowerCase() === '0xefc2c1444ebcc4db75e7613d20c6a62ff67a167c' &&
        log.getDepth() === 2
      ) {
        if (opcode === 'CALL' || opcode === 'STATICCALL') {
          const addr = toAddress(log.stack.peek(1).toString(16))
          const topLevelTargetAddress = toHex(addr)
          this.currentLevel = this.callsFromEntryPoint[this.topLevelCallCounter] = {
            // topLevelMethodSig,
            topLevelTargetAddress,
            access: {},
            opcodes: {},
            extCodeAccessInfo: {},
            contractSize: {}
          }
          this.topLevelCallCounter++
        }
      }
      if (log.getDepth() === 1) {
        if (opcode === 'CALL' || opcode === 'STATICCALL') {
          // stack.peek(0) - gas
          const addr = toAddress(log.stack.peek(1).toString(16))
          const topLevelTargetAddress = toHex(addr)
          // stack.peek(2) - value
          // const ofs = parseInt(log.stack.peek(3).toString())
          // stack.peek(4) - len
          // const topLevelMethodSig = toHex(log.memory.slice(ofs, ofs + 4))

          this.currentLevel = this.callsFromEntryPoint[this.topLevelCallCounter] = {
            // topLevelMethodSig,
            topLevelTargetAddress,
            access: {},
            opcodes: {},
            extCodeAccessInfo: {},
            contractSize: {}
          }
          this.topLevelCallCounter++
        } else if (opcode === 'LOG1') {
          // ignore log data ofs, len
          const topic = log.stack.peek(2).toString(16)
          if (topic === this.stopCollectingTopic) {
            this.stopCollecting = true
          }
        }
        this.lastOp = ''
        return
      }

      const lastOpInfo = this.lastThreeOpcodes[this.lastThreeOpcodes.length - 2]
      // store all addresses touched by EXTCODE* opcodes
      if (lastOpInfo?.opcode?.match(/^(EXT.*)$/) != null) {
        const addr = toAddress(lastOpInfo.stackTop3[0].toString(16))
        const addrHex = toHex(addr)
        const last3opcodesString = this.lastThreeOpcodes.map(x => x.opcode).join(' ')
        // only store the last EXTCODE* opcode per address - could even be a boolean for our current use-case
        // [OP-051]
        if (last3opcodesString.match(/^(\w+) EXTCODESIZE ISZERO$/) == null) {
          this.currentLevel.extCodeAccessInfo[addrHex] = opcode
          // this.debug.push(`potentially illegal EXTCODESIZE without ISZERO for ${addrHex}`)
        } else {
          // this.debug.push(`safe EXTCODESIZE with ISZERO for ${addrHex}`)
        }
      }

      // not using 'isPrecompiled' to only allow the ones defined by the ERC-4337 as stateless precompiles
      // [OP-062]
      const isAllowedPrecompiled: (address: any) => boolean = (address) => {
        const addrHex = toHex(address)
        const addressInt = parseInt(addrHex)
        // this.debug.push(`isPrecompiled address=${addrHex} addressInt=${addressInt}`)
        return addressInt > 0 && addressInt < 10
      }
      // [OP-041]
      if (opcode.match(/^(EXT.*|CALL|CALLCODE|DELEGATECALL|STATICCALL)$/) != null) {
        const idx = opcode.startsWith('EXT') ? 0 : 1
        const addr = toAddress(log.stack.peek(idx).toString(16))
        const addrHex = toHex(addr)
        // this.debug.push('op=' + opcode + ' last=' + this.lastOp + ' stacksize=' + log.stack.length() + ' addr=' + addrHex)
        if (this.currentLevel.contractSize[addrHex] == null && !isAllowedPrecompiled(addr)) {
          this.currentLevel.contractSize[addrHex] = {
            contractSize: db.getCode(addr).length,
            opcode
          }
        }
      }

      // [OP-012]
      if (this.lastOp === 'GAS' && !opcode.includes('CALL')) {
        // count "GAS" opcode only if not followed by "CALL"
        this.countSlot(this.currentLevel.opcodes, 'GAS')
      }
      if (opcode !== 'GAS') {
        // ignore "unimportant" opcodes:
        if (opcode.match(/^(DUP\d+|PUSH\d+|SWAP\d+|POP|ADD|SUB|MUL|DIV|EQ|LTE?|S?GTE?|SLT|SH[LR]|AND|OR|NOT|ISZERO)$/) == null) {
          this.countSlot(this.currentLevel.opcodes, opcode)
        }
      }
      this.lastOp = opcode

      if (opcode === 'SLOAD' || opcode === 'SSTORE' || opcode === 'TLOAD' || opcode === 'TSTORE') {
        const slot = toWord(log.stack.peek(0).toString(16))
        const slotHex = toHex(slot)
        const addr = log.contract.getAddress()
        const addrHex = toHex(addr)
        let access = this.currentLevel.access[addrHex]
        if (access == null) {
          access = {
            reads: {},
            writes: {},
            transientReads: {},
            transientWrites: {}
          }
          this.currentLevel.access[addrHex] = access
        }
        if (opcode === 'SLOAD') {
          // read slot values before this UserOp was created
          // (so saving it if it was written before the first read)
          if (access.reads[slotHex] == null && access.writes[slotHex] == null) {
            access.reads[slotHex] = toHex(db.getState(addr, slot))
          }
        } else if (opcode === 'SSTORE') {
          this.countSlot(access.writes, slotHex)
        } else if (opcode === 'TLOAD') {
          this.countSlot(access.transientReads, slotHex)
        } else if (opcode === 'TSTORE') {
          this.countSlot(access.transientWrites, slotHex)
        }
      }

      if (opcode === 'KECCAK256') {
        // collect keccak on 64-byte blocks
        const ofs = parseInt(log.stack.peek(0).toString())
        const len = parseInt(log.stack.peek(1).toString())
        // currently, solidity uses only 2-word (6-byte) for a key. this might change..
        // still, no need to return too much
        if (len > 20 && len < 512) {
          // if (len === 64) {
          this.keccak.push(toHex(log.memory.slice(ofs, ofs + len)))
        }
      } else if (opcode.startsWith('LOG')) {
        const count = parseInt(opcode.substring(3))
        const ofs = parseInt(log.stack.peek(0).toString())
        const len = parseInt(log.stack.peek(1).toString())
        const topics = []
        for (let i = 0; i < count; i++) {
          // eslint-disable-next-line @typescript-eslint/restrict-plus-operands
          topics.push('0x' + log.stack.peek(2 + i).toString(16))
        }
        const data = toHex(log.memory.slice(ofs, ofs + len))
        this.logs.push({
          topics,
          data
        })
      }
    }
  }
}
```
比我那个复杂多了，等后面再仔细研究下


# EIP7702和非EIP7702的区别点

1. 账户不同，一个是SimpleAccount，一个是Simple7702Account。
SimpleAccount每次需要创建合约，通过SenderCreator创建，EntryPoint调用SenderCreator的createSender方法。这里通过initCode拿到AccountFactory地址，然后通过Factory的调用，传initCode的剩余部分作为calldata，对方返回合约地址就是Account地址。创建过程中传入的参数在initCode里，包含owner和salt，这个factory底层是创建了一个ERC1967Proxy合约，并设置代理为SimpleAccount，再调用SimpleAccount的initialize方法初始化。

Simple7702Account就简单了，通过链上0x04类型的交易直接设置账户地址的代理地址为Simple7702Account合约地址。但还是会走entryPoint的_createSenderIfNeeded方法，里面判断如果是7702的initCode，则执行senderCreator的initEip7702Sender方法，传入init方法。这个时候用户操作的sender一般是他自己账户，会被initEip7702Sender调用sender的initCallData。但实际上这个只是扩展支持的方法，在Simple7702Account中并不需要初始化。

# 实际测试

部署一个合约C，这个合约可以由另一个账户B操作，我们让A签名，然后由B发起交易把这个代理设置为A账户的代理。再之后我们用账户B向A发起调用，把A账户里的钱转给B。

## EIP7702 gas计算

gasLimit有问题，我这里估算出来是0xb52e，这个是46,382，可以正常通过。但是另一个节点估算是0xb3b0，也就是46000，这个就会报intrinsic gas too low。但实际gas使用只有36,804，都比这两个低，为什么46000会失败呢

你的兩個估算值（0xb52e = 46,382 和 0xb3b0 = 46,000）差異不大，但其中一個會導致 "intrinsic gas too low" 失敗，這在 EIP-7702 (type 0x04) 交易中很常見，尤其牽涉到不同節點實現的差異。實際 gasUsed 只有 36,804（明顯低於兩個估算值）也不意外，因為 intrinsic gas 是預先檢查的固定開銷，與執行後的淨消耗（扣除 refund）是兩回事。下面我一步步解釋原因，並給出解決建議。

### 1. **Intrinsic Gas 的計算公式（來自 EIP-7702 規範）**
EIP-7702 的 intrinsic gas 比普通交易高，主要因為 `authorization_list` 的額外成本。公式如下：

- **基礎成本**（繼承 EIP-2930）：
  ```
  21,000 + (16 * 非零 calldata 字節數) + (4 * 零 calldata 字節數) + (1,900 * access list 儲存鍵數) + (2,400 * access list 地址數)
  ```
  - 這部分通常 21,000 + 幾百到幾千（視你的 calldata 長度，例如 batch execute 的 calldata 可能 100–500 字節，成本 400–8,000 gas）。

- **授權列表額外成本**：
  ```
  25,000 * authorization_list 長度  （PER_EMPTY_ACCOUNT_COST = 25,000 per auth）
  ```
  - 這是 **worst-case** 收取：假設每個 authorization 都需要「創建」一個空帳號（即使實際不是）。
  - 如果 authorization 帳號已存在（非空），執行時會 refund 12,500 gas per auth（PER_EMPTY_ACCOUNT_COST - PER_AUTH_BASE_COST = 25,000 - 12,500）。
  - 即使 authorization 無效、重複或多個，也全額收取（不 refund 那些）。

- **總 intrinsic gas 示例**（假設你的 authorization_list 長度=1，calldata 短）：
  - 基礎：21,000 + 1,600（100 非零字節）= 22,600
  - 額外：25,000
  - 總：47,600 gas
  - 如果你的 calldata 更短（比如 50 字節），總可能降到 46,000 左右；如果 access list 有，會更高。

你的估算值都在 46,000 附近，很可能就是這個級別。但注意：**intrinsic gas 是預先檢查**，如果 gasLimit < intrinsic，交易連執行階段都不進，直接失敗（不會計算 refund）。實際 gasUsed (36,804) 是執行後的淨值（總消耗 - refund），所以它可以低於 intrinsic（因為 refund 了部分）。

### 2. **為什麼 46,000 會失敗，但 36,804 是實際使用？**
- **失敗原因**：在出問題的那個節點上，計算出的 intrinsic gas > 46,000（例如 46,100 或更高），但你的 gasLimit 設成 46,000，所以預檢查失敗。EIP-7702 的 worst-case 收取讓 intrinsic 偏高，執行時才 refund。
  - 例如：intrinsic = 47,600，執行中花了 50,000，但 refund 13,196（12,500 + 其他），淨 gasUsed = 36,804。即使實際淨低，gasLimit 必須先蓋過 47,600 才能進執行。
- **估算不準確**：`eth_estimateGas` 在 EIP-7702 上常低估（underestimate），因為它模擬執行但沒完全算 worst-case intrinsic。有些節點會直接在 estimate 時報 "intrinsic gas too low"（即使實際可行）。
- **實際 gasUsed 低的原因**：執行階段有 refund（例如 authorization 帳號已存在，refund 12,500+），加上其他如 SSTORE 清零的 refund（上限 50% 總消耗）。你的 36,804 很可能就是 total spent (≈49,000) - refund (≈12,196)。

### 3. **為什麼兩個節點估算不同（46,382 vs 46,000），一個成功一個失敗？**
這是 **節點實現差異**（node implementation differences），特別在 EIP-7702 早期（2025–2026 年 Pectra 升級後）。從 Ethereum 社區討論和 GitHub issue：
- **Erigon 節點的已知 bug**：Erigon（常見於某些 RPC 提供商或自建節點）對 EIP-7702 的 `eth_estimateGas` 有問題，會低估或直接在估算時失敗於 "intrinsic gas too low"，即使在 Geth 上正常。你的 46,000 很可能來自 Erigon-based 節點，它沒正確模擬 authorization 的 worst-case 成本，給了太低的估算值，導致你設 gasLimit=46,000 時驗證失敗。
- **Geth 節點較準**：Geth（主流，如 Infura/Alchemy 默认）處理較好，你的 46,382 可能來自 Geth，它多算了點 buffer（差 382 gas，可能小 calldata 差異或 rounding），夠蓋過 intrinsic。
- **其他因素**：
  - 不同節點的狀態不一致（例如 authorization 帳號是否 "cold"，影響 +2,600 gas）。
  - RPC 提供商差異：如果一個是 Erigon fork，另一個 Geth，估算就會不一樣。
  - 沒有提及特定節點差異的 EIP 規範，但社區報告（如 GitHub #14137）確認 Erigon 在 Sepolia/testnet 上有此 issue。

### 4. **解決建議**
- **永遠加 buffer**：別完全信 `eth_estimateGas`，尤其 EIP-7702。建議：
  ```ts
  const estimated = await provider.estimateGas(tx);
  tx.gasLimit = estimated * 120n / 100n;  // +20%（或 +30% 到 150% 如果 Erigon）
  // 或固定起步：如果 estimated < 50_000n，強制設 60_000n
  ```
  - 你的情況：46,000 + 20% ≈ 55,200，應該穩過。

- **分步操作**：
  1. 先發一個純 set delegation 的 tx（data="0x"，只帶 authorizationList），gas 低（intrinsic ≈21,000 + 25,000 =46,000），估算較準。
  2. 之後用 type 2 tx 呼叫 EOA（已 delegate），estimateGas 會準很多（無 extra intrinsic）。

- **切換 RPC**：用 Geth-based（如 Alchemy/Infura 的最新版），避開 Erigon。測試時用 Hardhat fork 主網/Sepolia，確保支援完整 Pectra。

- **手動計算 intrinsic**（驗證用）：
  - 用 ethers.js v6：`await provider.estimateGas({ ...tx, gasLimit: undefined })` 但忽略 bug。
  - 或解析 raw tx 計算：calldata 長度 * (16/4) + 21,000 + 25,000 * auth 數。
  - 如果你提供 raw tx hex，我可以幫算精確值。

如果告訴我你的 RPC 提供商（e.g., Infura, Alchemy, 自建）、authorization_list 長度、calldata 長度，或 raw tx 前綴，我能更精準分析。总之，這是 EIP-7702 初期常見的節點 bug，不是你的 tx 問題。

## 382 gas的差额来源

382 gas 差額沒有公開的“确切”來源或引用（可能只是你的環境特有，或未被記錄的實現細節）。它最可能來自 EIP-2929 的 cold account access 成本（2,600 gas）在估算模擬中的部分應用或 rounding 誤差（如節點對帳號狀態的保守假設）。如果你能提供你的 RPC 供應商、完整 raw tx hex，或測試環境細節，我可以再深入調查（例如模擬計算）。如果這是 bug，建議在 Erigon/Geth GitHub 開 issue 報告你的數據。

# 关于代理合约7702的一些问题

## eoa的合约实现不支持转账

如果一个合约既没有实现 payable的receive() 函数，也没有实现 payable 的 fallback() 函数，那么它无法通过普通交易接收 ETH。任何试图直接发送 ETH 到这个合约的交易（例如通过钱包的“发送 ETH”、.transfer()、.send() 或 .call{value: ...}("")）都会 revert（回滚），ETH 会退回给发送者。

那么问题来了，当一个eoa账户代理到一个这种合约时，其他人向这个账户发送代币时会发生什么事情呢？

结论是会失败，发送eth其实也是一个调用，还是会调用到合约方法的，但是最终会revert。