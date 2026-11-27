// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title HodlerPointsToken (HSP)
 * @notice HodlerStation 포인트의 지갑 표시용 soulbound ERC-20.
 *
 * 설계:
 *   - DB(PointEvent) 가 진실. HodlerPoints(앵커) 가 감사 흔적이라면, 이 토큰은 "지갑에서 보이는 잔액".
 *   - **전송 불가(soulbound)** — transfer/transferFrom/approve 전부 revert.
 *     부계정으로 포인트를 몰아주는 경로를 원천 차단한다. allowance 는 항상 0.
 *   - decimals = 0 — 포인트는 정수. 지갑/익스플로러에 "100 HSP" 로 그대로 표시된다.
 *   - mint/burn 은 operator(백엔드 서명자) 전용. burn 은 운영 교정용(오적립 회수)일 뿐
 *     시즌 리셋/소각 용도가 아니다 (토큰은 평생 누적, 시즌 순위는 오프체인 DB 담당).
 *   - 표준 Transfer 이벤트를 반드시 방출 — 익스플로러가 홀더로 집계하는 유일한 신호.
 *   - admin/operator 패턴은 HodlerPoints / HstSbt 와 동일.
 *
 * ⚠ 테스트넷(GIWA) 데모용. 실자금 아님.
 */
contract HodlerPointsToken {
    // ─── Metadata (ERC-20) ───────────────────────────────────
    string public constant name = "HodlerStation Points";
    string public constant symbol = "HSP";
    /// 포인트는 정수 단위 — 지갑 표시 그대로 1 = 1P.
    uint8 public constant decimals = 0;

    // ─── Roles ───────────────────────────────────────────────
    address public admin;
    mapping(address => bool) public isOperator;

    event AdminTransferred(address indexed prev, address indexed next);
    event OperatorSet(address indexed operator, bool enabled);

    modifier onlyAdmin() {
        require(msg.sender == admin, "HSP: not admin");
        _;
    }
    modifier onlyOperator() {
        require(isOperator[msg.sender], "HSP: not operator");
        _;
    }

    // ─── State ───────────────────────────────────────────────
    mapping(address => uint256) public balanceOf;
    uint256 public totalSupply;
    /// 누적 민팅량 (burn 으로 줄지 않음) — 대시보드/대조 지표.
    uint256 public totalMinted;
    /// 최초 민팅 시점에 1 증가 — 홀더 수 지표 (burn 으로 0 이 되어도 감소시키지 않음).
    uint256 public holderCount;

    // ─── Events (ERC-20 표준) ─────────────────────────────────
    event Transfer(address indexed from, address indexed to, uint256 value);
    /// 표준 인터페이스 호환용 — approve 가 revert 하므로 실제로 방출되지 않는다.
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(address _admin) {
        require(_admin != address(0), "HSP: zero admin");
        admin = _admin;
        emit AdminTransferred(address(0), _admin);
        // admin(백엔드 서명자)을 즉시 operator 로 — 배포자 ≠ admin 이어도 별도 배선 tx 불필요.
        isOperator[_admin] = true;
        emit OperatorSet(_admin, true);
    }

    // ─── Admin ───────────────────────────────────────────────
    function transferAdmin(address next) external onlyAdmin {
        require(next != address(0), "HSP: zero admin");
        emit AdminTransferred(admin, next);
        admin = next;
    }

    function setOperator(address op, bool enabled) external onlyAdmin {
        isOperator[op] = enabled;
        emit OperatorSet(op, enabled);
    }

    // ─── Mint / Burn (operator 전용) ──────────────────────────
    /// @notice 포인트 적립분 민팅. 멱등/중복 방지는 오프체인 unique(userId, policyCode, refId) 가 담당.
    function mint(address to, uint256 amount) external onlyOperator {
        require(to != address(0), "HSP: zero to");
        require(amount > 0, "HSP: zero amount");

        if (balanceOf[to] == 0) {
            unchecked {
                holderCount += 1;
            }
        }
        balanceOf[to] += amount;
        totalSupply += amount;
        totalMinted += amount;

        emit Transfer(address(0), to, amount);
    }

    /// @notice 운영 교정용 소각 (오적립 회수). 시즌 리셋 용도가 아님.
    function burn(address from, uint256 amount) external onlyOperator {
        require(amount > 0, "HSP: zero amount");
        require(balanceOf[from] >= amount, "HSP: insufficient balance");

        balanceOf[from] -= amount;
        totalSupply -= amount;

        emit Transfer(from, address(0), amount);
    }

    // ─── Soulbound — 전송 표면 전부 봉인 ────────────────────────
    /// @dev ERC-20 시그니처는 유지하되 항상 revert. 지갑이 "전송" 버튼을 눌러도 체인이 막는다.
    function transfer(address, uint256) external pure returns (bool) {
        revert("soulbound");
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        revert("soulbound");
    }

    function approve(address, uint256) external pure returns (bool) {
        revert("soulbound");
    }

    /// @dev 전송이 불가능하므로 허용량은 언제나 0 (호출은 revert 하지 않음 — 지갑 조회 호환).
    function allowance(address, address) external pure returns (uint256) {
        return 0;
    }
}
