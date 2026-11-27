// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title HodlerPointsLegacy (구 HodlerPoints v3)
 * @notice HodlerStation 범용 포인트 온체인 앵커 — non-transferable 누적 기록 전용.
 *
 * 설계:
 *   - DB(PointEvent) 가 진실. 이 컨트랙트는 감사 가능한 앵커 (검증 가능한 포인트).
 *   - accountId = keccak256(오프체인 userId) — 지갑 미연결 유저도 전원 앵커 대상.
 *   - record 는 operator(백엔드 서명자) 전용. transfer/차감 표면 없음 (non-transferable).
 *   - v3: attest(action, refId) — 유저 지갑 서명 액션 증명 (permissionless). 포인트
 *     지급/멱등은 오프체인(백엔드)이 tx 를 검증해 처리, 온체인은 조합당 1회만 강제.
 *   - totalOf[accountId] 누적 == 오프체인 lifetimeEarned 와 대조 가능.
 *   - admin/operator 패턴은 HstSbt 와 동일.
 *
 * ⚠ 테스트넷(GIWA) 데모용. 실자금 아님.
 *
 * ★ LEGACY — 이미 GIWA 에 배포·검증된 히스토리 보존용 (0xa7eed7171fcccb0b62c40173b1d7c27cf0fa2111).
 *   재배포하지 않는다. 신규 배포는 src/HodlerPoints.sol (통합 컨트랙트) 사용.
 */
contract HodlerPointsLegacy {
    // ─── Roles ───────────────────────────────────────────────
    address public admin;
    mapping(address => bool) public isOperator;

    event AdminTransferred(address indexed prev, address indexed next);
    event OperatorSet(address indexed operator, bool enabled);

    modifier onlyAdmin() {
        require(msg.sender == admin, "HPTS: not admin");
        _;
    }
    modifier onlyOperator() {
        require(isOperator[msg.sender], "HPTS: not operator");
        _;
    }

    // ─── State ───────────────────────────────────────────────
    /// accountId(keccak256(userId)) → 누적 적립 포인트. 차감 없음 (앵커 전용).
    mapping(bytes32 => uint256) public totalOf;
    /// season(utf8 right-pad bytes32, 없으면 bytes32(0)) → accountId → 시즌 누적.
    mapping(bytes32 => mapping(bytes32 => uint256)) public seasonTotalOf;
    /// 전체 앵커 이벤트 수 — 대시보드/데모 지표.
    uint256 public totalRecords;
    /// 전체 누적 포인트.
    uint256 public totalPoints;
    /// 유저 지갑 → 마지막 체크인 슬롯 (block.timestamp / 1 hours). 0 = 미체크인.
    mapping(address => uint256) public lastCheckInSlot;
    /// v3 — attest 재사용 방지. key = keccak256(abi.encodePacked(user, action, refId)).
    mapping(bytes32 => bool) public attestUsed;

    // ─── Events ──────────────────────────────────────────────
    event PointAwarded(
        bytes32 indexed accountId,
        bytes32 indexed season,
        bytes32 indexed policyCode,
        uint256 amount,
        bytes32 refId
    );

    /// 유저 지갑 서명 출석 체크 — slot = block.timestamp / 1 hours.
    event UserCheckIn(address indexed user, bytes32 indexed season, uint256 slot);

    /// v3 — 유저 지갑 서명 액션 증명 (미션 참여/보상/설문/컨버트 등 범용).
    event UserAttest(address indexed user, bytes32 indexed action, bytes32 refId);

    constructor(address _admin) {
        require(_admin != address(0), "HPTS: zero admin");
        admin = _admin;
        emit AdminTransferred(address(0), _admin);
        // admin(백엔드 서명자)을 즉시 operator 로 — 배포자 ≠ admin 이어도 별도 배선 tx 불필요.
        isOperator[_admin] = true;
        emit OperatorSet(_admin, true);
    }

    // ─── Admin ───────────────────────────────────────────────
    function transferAdmin(address next) external onlyAdmin {
        require(next != address(0), "HPTS: zero admin");
        emit AdminTransferred(admin, next);
        admin = next;
    }

    function setOperator(address op, bool enabled) external onlyAdmin {
        isOperator[op] = enabled;
        emit OperatorSet(op, enabled);
    }

    // ─── Record (operator 전용) ───────────────────────────────
    /// @notice 포인트 적립 앵커. 중복 방지는 오프체인 unique(userId, policyCode, refId) 가 담당.
    /// @param season 활성 시즌 코드 (utf8 right-pad). 시즌 밖 적립은 bytes32(0) 허용.
    function record(
        bytes32 accountId,
        bytes32 season,
        bytes32 policyCode,
        uint256 amount,
        bytes32 refId
    ) external onlyOperator {
        require(accountId != bytes32(0), "HPTS: zero account");
        require(policyCode != bytes32(0), "HPTS: zero policy");
        require(amount > 0, "HPTS: zero amount");

        totalOf[accountId] += amount;
        seasonTotalOf[season][accountId] += amount;
        unchecked {
            totalRecords += 1;
        }
        totalPoints += amount;

        emit PointAwarded(accountId, season, policyCode, amount, refId);
    }

    // ─── CheckIn (유저 지갑 — permissionless) ─────────────────
    /// @notice 유저 지갑 서명 출석 체크 — 시간(1 hours) 슬롯당 지갑별 1회 온체인 강제.
    ///         포인트 지급/멱등은 오프체인(백엔드)이 이 tx 를 검증해 처리한다.
    /// @param season 활성 시즌 코드 (utf8 right-pad). 시즌 밖 체크인은 bytes32(0) 허용.
    function checkIn(bytes32 season) external {
        uint256 slot = block.timestamp / 1 hours;
        require(lastCheckInSlot[msg.sender] < slot, "already checked in");
        lastCheckInSlot[msg.sender] = slot;
        emit UserCheckIn(msg.sender, season, slot);
    }

    // ─── Attest (유저 지갑 — permissionless, v3) ──────────────────
    /// @notice 유저 지갑 서명 액션 증명 — 백엔드가 이 tx 를 검증해 포인트를 지급한다.
    ///         (지갑, action, refId) 조합당 온체인 1회 — 재사용은 revert.
    /// @param action 액션 코드 (utf8 right-pad bytes32, 예: MISSION_JOIN).
    /// @param refId  액션 대상 식별자 (keccak256(utf8(id)) 또는 프론트 생성 nonce).
    function attest(bytes32 action, bytes32 refId) external {
        bytes32 key = keccak256(abi.encodePacked(msg.sender, action, refId));
        require(!attestUsed[key], "already attested");
        attestUsed[key] = true;
        emit UserAttest(msg.sender, action, refId);
    }
}
