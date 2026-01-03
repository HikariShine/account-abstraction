# 确定性部署合约Create2Factory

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

