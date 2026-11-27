// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title HodlerMissionBridge
 * @notice 파트너 프로젝트가 "이 지갑이 우리 목표를 달성했다" 를 남기는 공용 장부.
 *         HodlerStation 은 미션을 판정할 때 이 장부를 읽기만 한다.
 *
 * 왜 컨트랙트인가:
 *   파트너마다 API 를 붙이면 인증·스키마·엔드포인트가 매번 달라서 통합 비용이 파트너
 *   수에 비례한다. 주소 하나와 ABI 하나로 고정하면 파트너가 몇이든 읽는 코드가 같고,
 *   파트너는 우리 승인을 기다리지 않고 스스로 목표를 등록할 수 있다.
 *
 * 설계:
 *   - **admin 이 없다.** HodlerStation 을 포함해 누구도 남의 기록을 고치거나 지울 수
 *     없다. 이 장부의 값어치는 "기록한 파트너 말고는 아무도 못 건드린다" 에서 나온다.
 *     그래서 다른 HodlerStation 컨트랙트의 admin/operator 패턴을 여기서는 쓰지 않는다.
 *   - goalId = keccak256(owner, name) 이라 네임스페이스가 등록자 주소로 갈린다.
 *     남의 goalId 를 알아내도 owner 가 아니면 기록할 수 없다.
 *   - **달성 기록은 되돌릴 수 없다.** 이미 보상이 나간 미션의 근거가 사라지면 안 된다.
 *     잘못 기록했으면 목표를 새로 등록해서 쓴다.
 *   - 이미 달성한 지갑을 다시 기록해도 revert 하지 않고 건너뛴다. 배치 한 건 때문에
 *     전체가 되돌아가면 파트너가 어디까지 처리됐는지 알 수 없다.
 */
contract HodlerMissionBridge {
    struct Goal {
        address owner;
        string name;
    }

    /** goalId => 목표. owner 가 0 이면 미등록. */
    mapping(bytes32 => Goal) public goals;
    /**
     * goalId => 대리 기록자 세대. 소유권이 넘어가면 1 증가해서 구 owner 가 심어둔
     * 위임이 한꺼번에 무효가 된다. 매핑은 열거할 수 없어, 세대를 올리지 않으면 새
     * owner 는 무엇을 끊어야 할지 알 수조차 없다.
     */
    mapping(bytes32 => uint256) public attesterEpoch;
    mapping(bytes32 => mapping(uint256 => mapping(address => bool)))
        private _attesters;
    /** goalId => 지갑 => 달성 시각(unix seconds). 0 이면 미달성. */
    mapping(bytes32 => mapping(address => uint64)) public completedAt;

    /** 한 배치의 상한. 블록 가스 한도에 걸려 배치가 통째로 되돌아가는 것을 막는다. */
    uint256 public constant MAX_BATCH = 200;

    event GoalRegistered(
        bytes32 indexed goalId,
        address indexed owner,
        string name
    );
    event GoalOwnerTransferred(
        bytes32 indexed goalId,
        address indexed prevOwner,
        address indexed newOwner
    );
    event AttesterSet(
        bytes32 indexed goalId,
        address indexed attester,
        bool enabled
    );
    event Completed(
        bytes32 indexed goalId,
        address indexed wallet,
        uint64 at
    );
    /** 이미 달성했거나 주소가 비어 건너뛴 건. 배치가 통째로 실패하지 않게 알림만 낸다. */
    event CompletionSkipped(bytes32 indexed goalId, address indexed wallet);

    /** 지금 세대에서 유효한 대리 기록자인지. */
    function isAttester(
        bytes32 goalId,
        address who
    ) public view returns (bool) {
        return _attesters[goalId][attesterEpoch[goalId]][who];
    }

    modifier onlyGoalWriter(bytes32 goalId) {
        address owner = goals[goalId].owner;
        require(owner != address(0), "HMB: goal not found");
        require(
            msg.sender == owner || isAttester(goalId, msg.sender),
            "HMB: not authorized"
        );
        _;
    }

    /** 등록 전에 goalId 를 미리 계산할 때 쓴다. 등록자 주소가 섞여 충돌하지 않는다. */
    function goalIdFor(
        address owner,
        string memory name
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(owner, name));
    }

    /** 누구나 자기 목표를 등록한다. 승인 절차가 없는 것이 이 장부의 요점이다. */
    function registerGoal(
        string calldata name
    ) external returns (bytes32 goalId) {
        require(bytes(name).length > 0, "HMB: empty name");
        goalId = goalIdFor(msg.sender, name);
        require(goals[goalId].owner == address(0), "HMB: goal exists");
        goals[goalId] = Goal({owner: msg.sender, name: name});
        emit GoalRegistered(goalId, msg.sender, name);
    }

    /** 파트너 조직이 바뀌거나 키를 교체할 때. 기록된 달성 이력은 그대로 남는다. */
    function transferGoalOwner(bytes32 goalId, address newOwner) external {
        address owner = goals[goalId].owner;
        require(owner != address(0), "HMB: goal not found");
        require(msg.sender == owner, "HMB: not owner");
        require(newOwner != address(0), "HMB: zero owner");
        goals[goalId].owner = newOwner;
        // 구 owner 가 심어둔 대리 기록자를 전부 무효화한다. 이게 없으면 옛 게임 서버
        // 키가 새 owner 의 목표에 계속 기록할 수 있다.
        attesterEpoch[goalId] += 1;
        emit GoalOwnerTransferred(goalId, owner, newOwner);
    }

    /**
     * 대리 기록자 지정·해제. 게임 서버 키가 유출되면 owner 가 여기서 끊는다.
     * 이미 기록된 달성은 취소되지 않으므로, 유출 시 새 목표로 옮기는 편이 안전하다.
     */
    function setAttester(
        bytes32 goalId,
        address attester,
        bool enabled
    ) external {
        require(goals[goalId].owner != address(0), "HMB: goal not found");
        require(msg.sender == goals[goalId].owner, "HMB: not owner");
        require(attester != address(0), "HMB: zero attester");
        _attesters[goalId][attesterEpoch[goalId]][attester] = enabled;
        emit AttesterSet(goalId, attester, enabled);
    }

    function markCompleted(
        bytes32 goalId,
        address wallet
    ) external onlyGoalWriter(goalId) {
        _mark(goalId, wallet);
    }

    function markCompletedBatch(
        bytes32 goalId,
        address[] calldata wallets
    ) external onlyGoalWriter(goalId) {
        require(wallets.length <= MAX_BATCH, "HMB: batch too large");
        for (uint256 i = 0; i < wallets.length; i++) {
            _mark(goalId, wallets[i]);
        }
    }

    function _mark(bytes32 goalId, address wallet) private {
        if (wallet == address(0) || completedAt[goalId][wallet] != 0) {
            emit CompletionSkipped(goalId, wallet);
            return;
        }
        uint64 at = uint64(block.timestamp);
        completedAt[goalId][wallet] = at;
        emit Completed(goalId, wallet, at);
    }

    /** HodlerStation 이 미션 판정에 쓰는 유일한 호출. */
    function isCompleted(
        bytes32 goalId,
        address wallet
    ) external view returns (bool) {
        return completedAt[goalId][wallet] != 0;
    }
}
