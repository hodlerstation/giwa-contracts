// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/** HodlerPointsToken(HSP) 중 이 컨트랙트가 호출하는 표면만. */
interface IHodlerPointsToken {
    function mint(address to, uint256 amount) external;
}

/**
 * @title HodlerPoints
 * @notice HodlerStation 포인트 온체인 앵커 (통합) — 유저 서명(checkIn/attest) +
 *         **배치 기록 + HSP 민팅을 한 tx 로**. (구 HodlerPointsV4 — 이름만 개명, 로직 무변경)
 *
 * v3(HodlerPointsLegacy.sol) 대비 무엇이 달라졌나:
 *   - v3 는 적립 1건 = operator tx 2건 (`HodlerPoints.record` + `HodlerPointsToken.mint`).
 *     출석 1클릭이 출석·연속보너스·퀘스트보너스로 번지면 tx 4~6건이 단일 operator 지갑의
 *     FIFO 직렬 큐에 쌓여 병목이 됐다.
 *   - v4 는 `awardBatch(Award[])` 한 번으로 **다건 기록 + 다건 민팅**을 처리한다.
 *     백엔드는 1초 배치 윈도우(또는 100건 도달)로 모아 한 tx 만 발행한다.
 *
 * 설계 원칙 (v3 승계):
 *   - DB(PointEvent) 가 진실. 이 컨트랙트는 감사 가능한 앵커.
 *   - accountId = keccak256(오프체인 userId) — 지갑 미연결 유저도 전원 앵커 대상.
 *   - 유저가 직접 서명하는 `checkIn` / `attest` 는 v3 와 **완전히 동일** (프론트 호환).
 *   - 정상 항목은 v3 와 **같은 이벤트**를 방출한다 — `PointAwarded(...)` (익스플로러/인덱서
 *     호환) + HSP `Transfer(0x0, wallet, amount)` (홀더 집계 유지).
 *
 * v4 신규:
 *   - `refUsed[keccak256(accountId, policyCode, refId)]` — **컨트랙트 레벨 멱등성**.
 *     재시도가 같은 항목을 다시 보내도 두 번 적립되지 않는다.
 *   - `awardBatch` 는 항목별로 **revert 대신 skip** + `AwardSkipped(refKey, reason)`.
 *     한 항목(중복 refId 등) 때문에 배치 전체가 날아가면 재시도 폭풍이 나기 때문.
 *   - `wallet == address(0)` (지갑 미연결) 이면 기록만 하고 민팅은 건너뛴다.
 *   - `policyCode == MINT_ONLY` 는 **민팅만** 수행 (기록/PointAwarded 없음).
 *     유저 서명 tx(checkIn)로 이미 앵커된 이벤트가 민팅만 필요할 때 쓰는 경로 —
 *     덕분에 "기록형 + 민팅전용" 이 섞인 flush 도 여전히 tx 1건이다.
 *
 * 가스 (forge 실측, `test_batchOfMaxSizeSucceeds`):
 *   - 100건 전부 **신규 계정 + 신규 지갑**(모든 슬롯 cold) 최악 케이스에서 약 10.3M.
 *     즉 항목당 ~103k 가 상한이고, 재방문 유저 위주의 실사용 배치는 이보다 훨씬 싸다.
 *     GIWA 블록 가스 한도 6,000만 대비 5배 이상 여유 — 방어적으로 `MAX_BATCH = 100` 강제.
 *   - HSP 민팅은 이 컨트랙트가 토큰 컨트랙트의 **operator 로 등록**되어 외부 호출한다.
 *     민팅 revert 는 흡수하지 않고 그대로 전파(배치 전체 revert)한다 — 민팅 실패는
 *     데이터 문제가 아니라 배선(operator 미등록) 문제이므로 조용히 삼키면 안 된다.
 *     (백엔드는 전송 전 simulate 하므로 가스를 태우지 않고 즉시 표면화된다.)
 *
 * ⚠ 테스트넷(GIWA) 데모용. 실자금 아님.
 */
contract HodlerPoints {
    // ─── Roles ───────────────────────────────────────────────
    address public admin;
    mapping(address => bool) public isOperator;

    event AdminTransferred(address indexed prev, address indexed next);
    event OperatorSet(address indexed operator, bool enabled);
    event PointsTokenSet(address indexed prev, address indexed next);

    modifier onlyAdmin() {
        require(msg.sender == admin, "HPTS: not admin");
        _;
    }
    modifier onlyOperator() {
        require(isOperator[msg.sender], "HPTS: not operator");
        _;
    }

    // ─── Batch config ────────────────────────────────────────
    /// 한 tx 당 항목 상한 — 블록 가스 한도 방어 (백엔드 배치 윈도우 상한과 동일하게 유지).
    uint256 public constant MAX_BATCH = 100;

    /// 이 policyCode 로 들어온 항목은 **민팅만** 수행 (누적/PointAwarded 없음).
    /// 유저 서명 checkIn 처럼 유저 tx 가 이미 앵커인 이벤트 전용.
    bytes32 public constant MINT_ONLY = bytes32("__MINT_ONLY__");

    // ─── Skip reasons (AwardSkipped.reason) ──────────────────
    bytes32 public constant R_ZERO_ACCOUNT = bytes32("zero-account");
    bytes32 public constant R_ZERO_POLICY = bytes32("zero-policy");
    bytes32 public constant R_ZERO_AMOUNT = bytes32("zero-amount");
    bytes32 public constant R_DUP_REF = bytes32("dup-ref");
    bytes32 public constant R_NO_WALLET = bytes32("no-wallet");
    bytes32 public constant R_NO_TOKEN = bytes32("no-token");

    /// 단건 경로(`recordAndMint`) 에서 skip 사유를 그대로 revert 로 노출.
    error AwardRejected(bytes32 reason);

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
    /// attest 재사용 방지. key = keccak256(abi.encodePacked(user, action, refId)).
    mapping(bytes32 => bool) public attestUsed;
    /// v4 — 적립 멱등 키. key = keccak256(abi.encodePacked(accountId, policyCode, refId)).
    mapping(bytes32 => bool) public refUsed;

    /// HSP(soulbound ERC-20) 컨트랙트. zero 면 민팅 경로 전체가 skip 된다 (배선 전 안전).
    IHodlerPointsToken public pointsToken;

    // ─── Types ───────────────────────────────────────────────
    struct Award {
        /// keccak256(오프체인 userId).
        bytes32 accountId;
        /// 유저 지갑 (미연결이면 address(0) — 기록만, 민팅 skip).
        address wallet;
        /// 활성 시즌 코드 (utf8 right-pad, 없으면 bytes32(0)).
        bytes32 season;
        /// 정책 코드 (utf8 right-pad). MINT_ONLY 면 민팅만 수행.
        bytes32 policyCode;
        uint256 amount;
        /// 적립 식별자 — 오프체인 unique(userId, policyCode, refId) 와 1:1.
        bytes32 refId;
    }

    // ─── Events ──────────────────────────────────────────────
    /// v3 와 **동일 시그니처** — 익스플로러/인덱서 호환.
    event PointAwarded(
        bytes32 indexed accountId,
        bytes32 indexed season,
        bytes32 indexed policyCode,
        uint256 amount,
        bytes32 refId
    );

    /// 유저 지갑 서명 출석 체크 — slot = block.timestamp / 1 hours.
    event UserCheckIn(address indexed user, bytes32 indexed season, uint256 slot);

    /// 유저 지갑 서명 액션 증명 (미션 참여/보상/설문/컨버트 등 범용).
    event UserAttest(address indexed user, bytes32 indexed action, bytes32 refId);

    /// v4 — HSP 민팅이 실제로 수행된 항목 (토큰 Transfer 와 짝. 오프체인 대조용).
    event PointMinted(bytes32 indexed accountId, address indexed wallet, uint256 amount, bytes32 refId);

    /// v4 — 배치 안에서 건너뛴 항목. revert 대신 이 이벤트로 사유를 남긴다.
    event AwardSkipped(bytes32 indexed refKey, bytes32 reason);

    /// v4 — 배치 요약 (모니터링/부하 테스트 지표).
    event BatchAwarded(uint256 awarded, uint256 skipped, uint256 totalAmount);

    constructor(address _admin, address _pointsToken) {
        require(_admin != address(0), "HPTS: zero admin");
        admin = _admin;
        emit AdminTransferred(address(0), _admin);
        // admin(백엔드 서명자)을 즉시 operator 로 — 배포자 ≠ admin 이어도 별도 배선 tx 불필요.
        isOperator[_admin] = true;
        emit OperatorSet(_admin, true);
        // 토큰은 나중에 배선해도 된다 (zero 면 민팅 skip). 배포 시 알고 있으면 여기서 주입.
        if (_pointsToken != address(0)) {
            pointsToken = IHodlerPointsToken(_pointsToken);
            emit PointsTokenSet(address(0), _pointsToken);
        }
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

    /// @notice HSP 토큰 배선. 이 컨트랙트가 토큰의 operator 로도 등록돼 있어야 민팅이 성공한다.
    ///         (토큰 admin 이 `HodlerPointsToken.setOperator(address(this), true)` 호출)
    function setPointsToken(address token) external onlyAdmin {
        emit PointsTokenSet(address(pointsToken), token);
        pointsToken = IHodlerPointsToken(token);
    }

    // ─── Idempotency key ─────────────────────────────────────
    /// @notice 적립 멱등 키 — 오프체인 unique(userId, policyCode, refId) 와 1:1.
    function refKeyOf(
        bytes32 accountId,
        bytes32 policyCode,
        bytes32 refId
    ) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(accountId, policyCode, refId));
    }

    // ─── Award (operator 전용, v4) ────────────────────────────
    /// @notice 단건 기록 + 민팅. 배치의 단일 항목 버전 — skip 사유는 revert 로 노출된다.
    ///         **재시도 경로는 `awardBatch` 를 쓸 것** (중복 refId 를 revert 없이 흡수).
    function recordAndMint(Award calldata a) external onlyOperator {
        (bytes32 reason, bytes32 key, bool mintOnly) = _classify(a);
        if (reason != bytes32(0)) revert AwardRejected(reason);
        _apply(a, key, mintOnly);
        emit BatchAwarded(1, 0, a.amount);
    }

    /// @notice 다건 기록 + 민팅을 **한 tx 로**. 항목별 문제는 revert 하지 않고 skip 한다.
    /// @dev 배치 내 중복 refId 도 두 번째부터 skip 된다 (refUsed 를 루프 중 즉시 마킹).
    function awardBatch(Award[] calldata items) external onlyOperator {
        uint256 n = items.length;
        require(n > 0, "HPTS: empty batch");
        require(n <= MAX_BATCH, "HPTS: batch too large");

        uint256 awarded;
        uint256 skipped;
        uint256 sum;
        for (uint256 i; i < n; ) {
            (bytes32 reason, bytes32 key, bool mintOnly) = _classify(items[i]);
            if (reason != bytes32(0)) {
                emit AwardSkipped(key, reason);
                unchecked {
                    skipped += 1;
                    i += 1;
                }
                continue;
            }
            _apply(items[i], key, mintOnly);
            unchecked {
                awarded += 1;
                sum += items[i].amount;
                i += 1;
            }
        }
        emit BatchAwarded(awarded, skipped, sum);
    }

    /// @dev 항목 검증. reason == 0 이면 정상 처리 대상.
    function _classify(
        Award calldata a
    ) internal view returns (bytes32 reason, bytes32 key, bool mintOnly) {
        mintOnly = a.policyCode == MINT_ONLY;
        key = keccak256(abi.encodePacked(a.accountId, a.policyCode, a.refId));
        if (a.accountId == bytes32(0)) return (R_ZERO_ACCOUNT, key, mintOnly);
        if (a.policyCode == bytes32(0)) return (R_ZERO_POLICY, key, mintOnly);
        if (a.amount == 0) return (R_ZERO_AMOUNT, key, mintOnly);
        if (refUsed[key]) return (R_DUP_REF, key, mintOnly);
        // 민팅 전용 항목인데 민팅할 수 없으면 아무 일도 안 하면서 멱등 키만 태우게 된다 → skip.
        if (mintOnly && a.wallet == address(0)) return (R_NO_WALLET, key, mintOnly);
        if (mintOnly && address(pointsToken) == address(0)) return (R_NO_TOKEN, key, mintOnly);
        return (bytes32(0), key, mintOnly);
    }

    /// @dev 검증을 통과한 항목 적용. 민팅 revert 는 전파한다 (배선 문제를 숨기지 않는다).
    function _apply(Award calldata a, bytes32 key, bool mintOnly) internal {
        refUsed[key] = true;

        if (!mintOnly) {
            totalOf[a.accountId] += a.amount;
            seasonTotalOf[a.season][a.accountId] += a.amount;
            unchecked {
                totalRecords += 1;
            }
            totalPoints += a.amount;
            emit PointAwarded(a.accountId, a.season, a.policyCode, a.amount, a.refId);
        }

        // 지갑 미연결(=address(0)) 이면 기록만. 토큰 미배선이면 민팅 경로 자체를 skip.
        if (a.wallet != address(0) && address(pointsToken) != address(0)) {
            pointsToken.mint(a.wallet, a.amount);
            emit PointMinted(a.accountId, a.wallet, a.amount, a.refId);
        }
    }

    // ─── Record (v3 호환, operator 전용) ──────────────────────
    /// @notice v3 `record` 와 동일 시그니처/이벤트. v4 에서는 refUsed 멱등 가드가 추가됐다
    ///         (같은 (accountId, policyCode, refId) 재기록은 revert).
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
        bytes32 key = keccak256(abi.encodePacked(accountId, policyCode, refId));
        require(!refUsed[key], "HPTS: dup ref");

        refUsed[key] = true;
        totalOf[accountId] += amount;
        seasonTotalOf[season][accountId] += amount;
        unchecked {
            totalRecords += 1;
        }
        totalPoints += amount;

        emit PointAwarded(accountId, season, policyCode, amount, refId);
    }

    // ─── CheckIn (유저 지갑 — permissionless, v2 동일) ─────────
    /// @notice 유저 지갑 서명 출석 체크 — 시간(1 hours) 슬롯당 지갑별 1회 온체인 강제.
    ///         포인트 지급/멱등은 오프체인(백엔드)이 이 tx 를 검증해 처리한다.
    function checkIn(bytes32 season) external {
        uint256 slot = block.timestamp / 1 hours;
        require(lastCheckInSlot[msg.sender] < slot, "already checked in");
        lastCheckInSlot[msg.sender] = slot;
        emit UserCheckIn(msg.sender, season, slot);
    }

    // ─── Attest (유저 지갑 — permissionless, v3 동일) ──────────
    /// @notice 유저 지갑 서명 액션 증명 — (지갑, action, refId) 조합당 온체인 1회.
    function attest(bytes32 action, bytes32 refId) external {
        bytes32 key = keccak256(abi.encodePacked(msg.sender, action, refId));
        require(!attestUsed[key], "already attested");
        attestUsed[key] = true;
        emit UserAttest(msg.sender, action, refId);
    }
}
