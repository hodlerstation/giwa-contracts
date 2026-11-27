// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title HodlerSbt
 * @notice HodlerStation 업적(achievement) SBT — 최소 ERC-721 + ERC-5192(Minimal Soulbound Token).
 *         HST 토큰과 무관한 소울바운드 업적 증표 (구명칭 HstSbt 에서 개명).
 *
 * 설계:
 *   - soulbound: transfer/approve 전면 revert. 발행(mint)/철회(burn)는 operator 만.
 *   - achievementId = keccak256(오프체인 achievement UUID). (holder, achievementId) 당 1개.
 *   - tokenURI = baseURI + tokenId — 메타데이터는 앱 API 가 서빙 (admin 이 baseURI 교체 가능).
 *   - operator = 백엔드 서명자 (HstToken 과 동일한 admin/operator 패턴).
 *   - 모든 상태 변화는 ERC-721 Transfer 이벤트로 방출 (mint: from=0, burn: to=0).
 *
 * ⚠ 테스트넷(GIWA) 데모용. 실자금 아님.
 */
contract HodlerSbt {
    // ─── Roles ───────────────────────────────────────────────
    address public admin;
    mapping(address => bool) public isOperator;

    event AdminTransferred(address indexed prev, address indexed next);
    event OperatorSet(address indexed operator, bool enabled);

    modifier onlyAdmin() {
        require(msg.sender == admin, "HSBT: not admin");
        _;
    }
    modifier onlyOperator() {
        require(isOperator[msg.sender], "HSBT: not operator");
        _;
    }

    // ─── ERC-721 metadata ────────────────────────────────────
    string public constant name = "HodlerStation Achievement SBT";
    string public constant symbol = "HSBT";
    string public baseURI;

    // ─── State ───────────────────────────────────────────────
    uint256 public nextId = 1;
    uint256 public totalSupply;

    mapping(uint256 => address) private _owners;
    mapping(address => uint256) public balanceOf;
    /// tokenId → achievementId (keccak256(achievement UUID))
    mapping(uint256 => bytes32) public achievementOf;
    /// holder → achievementId → tokenId (0 = 미보유). 중복 발행 방지 + 역조회.
    mapping(address => mapping(bytes32 => uint256)) public tokenOf;

    // ─── Events ──────────────────────────────────────────────
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    /// ERC-5192 — 발행 시점부터 영구 잠금.
    event Locked(uint256 tokenId);
    event BaseURISet(string baseURI);

    constructor(address _admin, string memory _baseURI) {
        require(_admin != address(0), "HSBT: zero admin");
        admin = _admin;
        baseURI = _baseURI;
        emit AdminTransferred(address(0), _admin);
        // admin(백엔드 서명자)을 즉시 operator 로 — 배포자 ≠ admin 이어도 별도 배선 tx 불필요.
        isOperator[_admin] = true;
        emit OperatorSet(_admin, true);
    }

    // ─── Admin ───────────────────────────────────────────────
    function transferAdmin(address next) external onlyAdmin {
        require(next != address(0), "HSBT: zero admin");
        emit AdminTransferred(admin, next);
        admin = next;
    }

    function setOperator(address op, bool enabled) external onlyAdmin {
        isOperator[op] = enabled;
        emit OperatorSet(op, enabled);
    }

    function setBaseURI(string calldata uri) external onlyAdmin {
        baseURI = uri;
        emit BaseURISet(uri);
    }

    // ─── Mint / Burn (operator 전용) ──────────────────────────
    /// @notice 업적 SBT 발행. (to, achievementId) 당 1개 — 중복 발행 revert.
    function mint(address to, bytes32 achievementId) external onlyOperator returns (uint256 tokenId) {
        require(to != address(0), "HSBT: mint to zero");
        require(achievementId != bytes32(0), "HSBT: zero achievement");
        require(tokenOf[to][achievementId] == 0, "HSBT: already granted");

        tokenId = nextId++;
        _owners[tokenId] = to;
        unchecked {
            balanceOf[to] += 1;
            totalSupply += 1;
        }
        achievementOf[tokenId] = achievementId;
        tokenOf[to][achievementId] = tokenId;

        emit Transfer(address(0), to, tokenId);
        emit Locked(tokenId);
    }

    /// @notice 업적 철회 (admin revoke 대응). 소각 후 재발행 가능.
    function burn(uint256 tokenId) external onlyOperator {
        address owner = _owners[tokenId];
        require(owner != address(0), "HSBT: nonexistent");

        bytes32 achievementId = achievementOf[tokenId];
        delete _owners[tokenId];
        delete achievementOf[tokenId];
        delete tokenOf[owner][achievementId];
        unchecked {
            balanceOf[owner] -= 1;
            totalSupply -= 1;
        }
        emit Transfer(owner, address(0), tokenId);
    }

    // ─── Views ───────────────────────────────────────────────
    function ownerOf(uint256 tokenId) public view returns (address) {
        address owner = _owners[tokenId];
        require(owner != address(0), "HSBT: nonexistent");
        return owner;
    }

    /// ERC-5192 — 존재하는 토큰은 항상 잠김.
    function locked(uint256 tokenId) external view returns (bool) {
        require(_owners[tokenId] != address(0), "HSBT: nonexistent");
        return true;
    }

    function tokenURI(uint256 tokenId) external view returns (string memory) {
        require(_owners[tokenId] != address(0), "HSBT: nonexistent");
        return string(abi.encodePacked(baseURI, _toString(tokenId)));
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return
            interfaceId == 0x01ffc9a7 || // ERC-165
            interfaceId == 0x80ac58cd || // ERC-721
            interfaceId == 0x5b5e139f || // ERC-721 Metadata
            interfaceId == 0xb45a3c0e;   // ERC-5192
    }

    // ─── Soulbound — ERC-721 전송/승인 표면은 노출하되 전부 차단 ──
    function transferFrom(address, address, uint256) external pure {
        revert("HSBT: soulbound");
    }

    function safeTransferFrom(address, address, uint256) external pure {
        revert("HSBT: soulbound");
    }

    function safeTransferFrom(address, address, uint256, bytes calldata) external pure {
        revert("HSBT: soulbound");
    }

    function approve(address, uint256) external pure {
        revert("HSBT: soulbound");
    }

    function setApprovalForAll(address, bool) external pure {
        revert("HSBT: soulbound");
    }

    function getApproved(uint256) external pure returns (address) {
        return address(0);
    }

    function isApprovedForAll(address, address) external pure returns (bool) {
        return false;
    }

    // ─── Utils ───────────────────────────────────────────────
    function _toString(uint256 value) private pure returns (string memory) {
        if (value == 0) return "0";
        uint256 temp = value;
        uint256 digits;
        while (temp != 0) {
            digits++;
            temp /= 10;
        }
        bytes memory buffer = new bytes(digits);
        while (value != 0) {
            digits -= 1;
            buffer[digits] = bytes1(uint8(48 + (value % 10)));
            value /= 10;
        }
        return string(buffer);
    }
}
