// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IERC20Gate {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface ITreasuryDeposit {
    function deposit(uint256 usdtAmount) external;
}

/**
 * @title HstOpGate
 * @notice 체인 수준 멱등 관문. 백엔드의 모든 HstTreasury 상태 변경 호출은 이 컨트랙트를 거쳐
 *         `opId` (업무 연산 하나에 고정된 bytes32) 를 함께 싣는다. 같은 opId 의 두 번째 호출은
 *         체인이 거절한다. 그래서 백엔드가 어떤 이유로 같은 연산을 두 번 서명·전송해도 잔액은 한 번만 바뀐다.
 *
 * 왜 새 컨트랙트인가:
 *   HstToken·HstTreasury 는 프록시가 없는 컨트랙트라 함수를 고칠 수 없다. 두 컨트랙트를 다시 배포하면
 *   잔액·lot·담보를 전부 옮겨야 한다. 이 관문은 기존 HstTreasury 의 operator 로 등록되기만 하면 되므로
 *   상태 이전이 없다. 전환이 끝나면 admin 이 treasury 에서 operator EOA 권한을 내려
 *   관문을 거치지 않는 쓰기를 체인에서 막는다.
 *
 * 규칙:
 *   - opId 는 0 이 아니어야 한다.
 *   - 실행 기록은 내부 호출이 성공했을 때만 남는다 (실패하면 tx 전체가 되돌려져 기록도 사라진다).
 *   - 허용된 함수 선택자만 전달한다 (admin 이 관리). 관문이 임의 호출 프록시가 되지 않게 한다.
 *   - `doneAt(opId)` 로 복구 코드가 "이 연산이 체인에 반영됐는가" 를 직접 묻는다.
 */
contract HstOpGate {
    address public admin;
    address public pendingAdmin;
    mapping(address => bool) public isOperator;

    /** 대상 HstTreasury. */
    address public immutable target;
    /** 담보 예치 경유용 USDT. */
    IERC20Gate public immutable usdt;

    /** opId → 실행된 블록 번호 (0 = 미실행). */
    mapping(bytes32 => uint256) public doneAt;
    /** 전달을 허용한 HstTreasury 함수 선택자. */
    mapping(bytes4 => bool) public allowedSelector;

    uint256 public totalExecuted;

    error NotAdmin();
    error NotOperator();
    error ZeroAddress();
    error ZeroOpId();
    error LengthMismatch();
    error SelectorNotAllowed(bytes4 selector);
    error OpAlreadyDone(bytes32 opId, uint256 doneAtBlock);
    error UsdtPullFailed();

    event AdminTransferStarted(address indexed current, address indexed pending);
    event AdminTransferred(address indexed prev, address indexed next);
    event OperatorSet(address indexed operator, bool enabled);
    event SelectorSet(bytes4 indexed selector, bool allowed);
    /** 실행된 연산. dataHash 는 전달한 calldata 의 keccak256 (감사용). */
    event OpExecuted(bytes32 indexed opId, bytes4 indexed selector, bytes32 dataHash);
    /** 묶음 안에서 이미 실행된 연산을 건너뜀. */
    event OpSkipped(bytes32 indexed opId, uint256 doneAtBlock);

    modifier onlyAdmin() {
        if (msg.sender != admin) revert NotAdmin();
        _;
    }

    modifier onlyOperator() {
        if (!isOperator[msg.sender]) revert NotOperator();
        _;
    }

    constructor(address _admin, address _target, address _usdt, bytes4[] memory selectors) {
        if (_admin == address(0) || _target == address(0) || _usdt == address(0)) revert ZeroAddress();
        admin = _admin;
        target = _target;
        usdt = IERC20Gate(_usdt);
        for (uint256 i = 0; i < selectors.length; i++) {
            allowedSelector[selectors[i]] = true;
            emit SelectorSet(selectors[i], true);
        }
        emit AdminTransferred(address(0), _admin);
    }

    // ─── 관리 ─────────────────────────────────────────────────
    function transferAdmin(address next) external onlyAdmin {
        if (next == address(0)) revert ZeroAddress();
        pendingAdmin = next;
        emit AdminTransferStarted(admin, next);
    }

    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert NotAdmin();
        emit AdminTransferred(admin, pendingAdmin);
        admin = pendingAdmin;
        pendingAdmin = address(0);
    }

    function setOperator(address op, bool enabled) external onlyAdmin {
        if (op == address(0)) revert ZeroAddress();
        isOperator[op] = enabled;
        emit OperatorSet(op, enabled);
    }

    function setSelector(bytes4 selector, bool allowed) external onlyAdmin {
        allowedSelector[selector] = allowed;
        emit SelectorSet(selector, allowed);
    }

    // ─── 실행 ─────────────────────────────────────────────────
    /**
     * 연산 하나를 실행한다. 이미 실행된 opId 면 되돌린다 (OpAlreadyDone).
     * 반환값은 HstTreasury 함수의 원래 반환 바이트 그대로다 (예: consumeUserHst 의 버킷별 차감량).
     */
    function exec(bytes32 opId, bytes calldata data) external onlyOperator returns (bytes memory) {
        uint256 at = doneAt[opId];
        if (at != 0) revert OpAlreadyDone(opId, at);
        return _run(opId, data);
    }

    /**
     * 여러 연산을 한 tx 로 실행한다. 이미 실행된 opId 는 건너뛴다 (OpSkipped).
     * 하나라도 내부 호출이 실패하면 tx 전체가 되돌려진다 — 다중 버킷 소각이 일부만 반영되는 일이 없다.
     */
    function execBatch(bytes32[] calldata opIds, bytes[] calldata data)
        external
        onlyOperator
        returns (uint256 executed, uint256 skipped)
    {
        if (opIds.length != data.length) revert LengthMismatch();
        for (uint256 i = 0; i < opIds.length; i++) {
            uint256 at = doneAt[opIds[i]];
            if (at != 0) {
                skipped++;
                emit OpSkipped(opIds[i], at);
                continue;
            }
            _run(opIds[i], data[i]);
            executed++;
        }
    }

    /**
     * 담보 예치도 관문을 거친다 (전환 뒤 operator EOA 가 treasury operator 가 아니게 되므로).
     * 호출자는 이 관문에 USDT approve 가 필요하다. 같은 opId 로 두 번 예치되지 않는다.
     */
    function depositCollateral(bytes32 opId, uint256 usdtAmount) external onlyOperator {
        if (opId == bytes32(0)) revert ZeroOpId();
        uint256 at = doneAt[opId];
        if (at != 0) revert OpAlreadyDone(opId, at);
        doneAt[opId] = block.number == 0 ? 1 : block.number;
        totalExecuted++;
        if (!usdt.transferFrom(msg.sender, address(this), usdtAmount)) revert UsdtPullFailed();
        usdt.approve(target, usdtAmount);
        ITreasuryDeposit(target).deposit(usdtAmount);
        emit OpExecuted(opId, ITreasuryDeposit.deposit.selector, keccak256(abi.encode(usdtAmount)));
    }

    // ─── 조회 ─────────────────────────────────────────────────
    function isDone(bytes32 opId) external view returns (bool) {
        return doneAt[opId] != 0;
    }

    /** 복구용 묶음 조회. 각 opId 의 실행 블록 (0 = 미실행). */
    function doneAtMany(bytes32[] calldata opIds) external view returns (uint256[] memory blocks) {
        blocks = new uint256[](opIds.length);
        for (uint256 i = 0; i < opIds.length; i++) blocks[i] = doneAt[opIds[i]];
    }

    // ─── 내부 ─────────────────────────────────────────────────
    function _run(bytes32 opId, bytes calldata data) internal returns (bytes memory ret) {
        if (opId == bytes32(0)) revert ZeroOpId();
        if (data.length < 4) revert SelectorNotAllowed(bytes4(0));
        bytes4 selector = bytes4(data[0:4]);
        if (!allowedSelector[selector]) revert SelectorNotAllowed(selector);
        // 효과를 먼저 기록한다 (재진입으로 같은 opId 를 다시 실행할 수 없다). 내부 호출이 실패하면
        // 아래 revert 로 이 기록도 함께 되돌려진다.
        doneAt[opId] = block.number == 0 ? 1 : block.number;
        totalExecuted++;
        bool ok;
        (ok, ret) = target.call(data);
        if (!ok) {
            // 내부 revert 사유를 그대로 전달한다 (백엔드의 잔액 부족 분류가 그대로 동작).
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
        emit OpExecuted(opId, selector, keccak256(data));
    }
}
