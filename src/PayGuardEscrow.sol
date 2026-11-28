// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
}

/// @title PayGuardEscrow
/// @notice Stablecoin invoice payments with confirmation of payee and escrowed release.
/// @dev Built for the Aevum Builder Challenge #1 (QDay Aevum testnet, tUSD8).
///      A merchant registers a payee profile (name hash + payout address). Before paying,
///      the payer confirms the payee name hash on-chain; funds move into escrow, not
///      straight to the merchant. The payer releases after delivery, the merchant can
///      claim after the dispute window, and the payer is refunded if delivery never
///      happens by the delivery deadline. Payer-side caps (per-payment and daily) and an
///      optional merchant allowlist bound the damage from a compromised or careless payer.
contract PayGuardEscrow {
    IERC20 public immutable token;
    address public immutable owner;

    uint64 public constant MAX_DISPUTE_WINDOW = 7 days;
    uint64 public constant MAX_DELIVERY_WINDOW = 30 days;

    bool public paymentsPaused;

    struct Merchant {
        bytes32 nameHash;
        address payout;
        uint256 maxInvoiceAmount;
        bool active;
        bool registered;
    }

    struct PayerPolicy {
        uint256 perPaymentCap;
        uint256 dailyCap;
        bool requireAllowlist;
        bool set;
    }

    enum InvoiceState {
        None,
        Created,
        Funded,
        Delivered,
        Released,
        Refunded,
        Cancelled
    }

    struct Invoice {
        address merchant;
        address payer;
        uint256 amount;
        uint64 payBy;
        uint64 deliveryDeadline;
        uint64 disputeWindow;
        uint64 deliveredAt;
        bytes32 nameHash;
        bytes32 memoHash;
        bool disputed;
        InvoiceState state;
    }

    mapping(address => Merchant) public merchants;
    mapping(address => PayerPolicy) public payerPolicies;
    mapping(address => mapping(address => bool)) public payerAllowlist;
    mapping(address => mapping(uint256 => uint256)) public spentOnDay;
    mapping(bytes32 => Invoice) public invoices;

    uint256 private _lock = 1;

    event MerchantRegistered(address indexed merchant, bytes32 nameHash, address payout, uint256 maxInvoiceAmount);
    event MerchantPayoutUpdated(address indexed merchant, address payout);
    event MerchantActiveSet(address indexed merchant, bool active);
    event PayerPolicySet(address indexed payer, uint256 perPaymentCap, uint256 dailyCap, bool requireAllowlist);
    event PayerAllowlistSet(address indexed payer, address indexed merchant, bool allowed);
    event InvoiceCreated(
        bytes32 indexed invoiceId, address indexed merchant, uint256 amount, uint64 payBy, bytes32 memoHash
    );
    event PayeeConfirmed(bytes32 indexed invoiceId, address indexed payer, address indexed merchant, bytes32 nameHash);
    event InvoiceFunded(bytes32 indexed invoiceId, address indexed payer, uint256 amount);
    event InvoiceDelivered(bytes32 indexed invoiceId, address indexed merchant);
    event InvoiceDisputed(bytes32 indexed invoiceId, address indexed payer);
    event InvoiceReleased(bytes32 indexed invoiceId, address indexed merchant, uint256 amount);
    event InvoiceRefunded(bytes32 indexed invoiceId, address indexed payer, uint256 amount);
    event InvoiceCancelled(bytes32 indexed invoiceId, address indexed merchant);
    event PaymentsPausedSet(bool paused);

    error NotOwner();
    error NotMerchant();
    error NotPayer();
    error PaymentsArePaused();
    error MerchantNotRegistered();
    error MerchantInactive();
    error InvalidAmount();
    error AmountAboveMerchantMax();
    error InvalidExpiry();
    error InvalidWindow();
    error InvoiceExists();
    error InvoiceNotFound();
    error WrongState();
    error PayeeMismatch();
    error MerchantNotAllowed();
    error PerPaymentCapExceeded();
    error DailyCapExceeded();
    error TransferFailed();
    error Reentrant();
    error AlreadyRegistered();
    error AlreadyDisputed();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrant();
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor(address token_) {
        token = IERC20(token_);
        owner = msg.sender;
    }

    // --- Merchant registry (confirmation of payee) ---

    /// @notice Registers a payee profile. The name hash is immutable afterwards so the
    ///         confirmation-of-payee identity a payer checked can never be swapped.
    function registerMerchant(bytes32 nameHash, uint256 maxInvoiceAmount) external {
        if (maxInvoiceAmount == 0) revert InvalidAmount();
        Merchant storage m = merchants[msg.sender];
        if (m.registered) revert AlreadyRegistered();
        m.nameHash = nameHash;
        m.payout = msg.sender;
        m.maxInvoiceAmount = maxInvoiceAmount;
        m.active = true;
        m.registered = true;
        emit MerchantRegistered(msg.sender, nameHash, msg.sender, maxInvoiceAmount);
    }

    function setMaxInvoiceAmount(uint256 maxInvoiceAmount) external {
        Merchant storage m = merchants[msg.sender];
        if (!m.registered) revert MerchantNotRegistered();
        if (maxInvoiceAmount == 0) revert InvalidAmount();
        m.maxInvoiceAmount = maxInvoiceAmount;
        emit MerchantRegistered(msg.sender, m.nameHash, m.payout, maxInvoiceAmount);
    }

    function updatePayout(address payout) external {
        Merchant storage m = merchants[msg.sender];
        if (!m.registered) revert MerchantNotRegistered();
        if (payout == address(0)) revert InvalidAmount();
        m.payout = payout;
        emit MerchantPayoutUpdated(msg.sender, payout);
    }

    function setMerchantActive(bool active) external {
        Merchant storage m = merchants[msg.sender];
        if (!m.registered) revert MerchantNotRegistered();
        m.active = active;
        emit MerchantActiveSet(msg.sender, active);
    }

    /// @notice Returns true when `merchant` is registered, active, and its name hash matches.
    function confirmPayee(address merchant, bytes32 expectedNameHash) public view returns (bool) {
        Merchant storage m = merchants[merchant];
        return m.registered && m.active && m.nameHash == expectedNameHash;
    }

    // --- Payer policy ---

    function setPayerPolicy(uint256 perPaymentCap, uint256 dailyCap, bool requireAllowlist) external {
        payerPolicies[msg.sender] =
            PayerPolicy({perPaymentCap: perPaymentCap, dailyCap: dailyCap, requireAllowlist: requireAllowlist, set: true});
        emit PayerPolicySet(msg.sender, perPaymentCap, dailyCap, requireAllowlist);
    }

    function setPayerAllowlist(address merchant, bool allowed) external {
        payerAllowlist[msg.sender][merchant] = allowed;
        emit PayerAllowlistSet(msg.sender, merchant, allowed);
    }

    // --- Invoices ---

    function createInvoice(
        bytes32 invoiceId,
        uint256 amount,
        uint64 payBy,
        uint64 deliveryWindow,
        uint64 disputeWindow,
        bytes32 memoHash
    ) external {
        Merchant storage m = merchants[msg.sender];
        if (!m.registered) revert MerchantNotRegistered();
        if (!m.active) revert MerchantInactive();
        if (amount == 0) revert InvalidAmount();
        if (amount > m.maxInvoiceAmount) revert AmountAboveMerchantMax();
        if (payBy <= block.timestamp) revert InvalidExpiry();
        if (deliveryWindow == 0 || deliveryWindow > MAX_DELIVERY_WINDOW) revert InvalidWindow();
        if (disputeWindow > MAX_DISPUTE_WINDOW) revert InvalidWindow();
        Invoice storage inv = invoices[invoiceId];
        if (inv.state != InvoiceState.None) revert InvoiceExists();

        inv.merchant = msg.sender;
        inv.amount = amount;
        inv.payBy = payBy;
        inv.deliveryDeadline = payBy + deliveryWindow;
        inv.disputeWindow = disputeWindow;
        inv.nameHash = m.nameHash;
        inv.memoHash = memoHash;
        inv.state = InvoiceState.Created;
        emit InvoiceCreated(invoiceId, msg.sender, amount, payBy, memoHash);
    }

    function cancelInvoice(bytes32 invoiceId) external {
        Invoice storage inv = invoices[invoiceId];
        if (inv.state == InvoiceState.None) revert InvoiceNotFound();
        if (msg.sender != inv.merchant) revert NotMerchant();
        if (inv.state != InvoiceState.Created) revert WrongState();
        inv.state = InvoiceState.Cancelled;
        emit InvoiceCancelled(invoiceId, msg.sender);
    }

    /// @notice Pays an invoice into escrow after confirming the payee name hash.
    function confirmAndPay(bytes32 invoiceId, bytes32 expectedNameHash) external nonReentrant {
        if (paymentsPaused) revert PaymentsArePaused();
        Invoice storage inv = invoices[invoiceId];
        if (inv.state == InvoiceState.None) revert InvoiceNotFound();
        if (inv.state != InvoiceState.Created) revert WrongState();
        if (block.timestamp > inv.payBy) revert InvalidExpiry();
        if (!confirmPayee(inv.merchant, expectedNameHash) || expectedNameHash != inv.nameHash) {
            revert PayeeMismatch();
        }

        PayerPolicy storage p = payerPolicies[msg.sender];
        if (p.set) {
            if (p.requireAllowlist && !payerAllowlist[msg.sender][inv.merchant]) revert MerchantNotAllowed();
            if (p.perPaymentCap != 0 && inv.amount > p.perPaymentCap) revert PerPaymentCapExceeded();
            if (p.dailyCap != 0) {
                uint256 day = block.timestamp / 1 days;
                uint256 spent = spentOnDay[msg.sender][day] + inv.amount;
                if (spent > p.dailyCap) revert DailyCapExceeded();
                spentOnDay[msg.sender][day] = spent;
            }
        }

        inv.payer = msg.sender;
        inv.state = InvoiceState.Funded;
        emit PayeeConfirmed(invoiceId, msg.sender, inv.merchant, expectedNameHash);
        uint256 balanceBefore = token.balanceOf(address(this));
        if (!token.transferFrom(msg.sender, address(this), inv.amount)) revert TransferFailed();
        // Reject fee-on-transfer style tokens: escrow must receive the full amount.
        if (token.balanceOf(address(this)) != balanceBefore + inv.amount) revert TransferFailed();
        emit InvoiceFunded(invoiceId, msg.sender, inv.amount);
    }

    function markDelivered(bytes32 invoiceId) external {
        Invoice storage inv = invoices[invoiceId];
        if (inv.state == InvoiceState.None) revert InvoiceNotFound();
        if (msg.sender != inv.merchant) revert NotMerchant();
        if (inv.state != InvoiceState.Funded) revert WrongState();
        inv.state = InvoiceState.Delivered;
        inv.deliveredAt = uint64(block.timestamp);
        emit InvoiceDelivered(invoiceId, msg.sender);
    }

    /// @notice Lets the payer dispute a delivery once, restarting the dispute window.
    /// @dev Without an arbitrator this is a brake, not a verdict: it delays the
    ///      merchant's automatic claim by one more dispute window while the parties
    ///      resolve off-chain. The payer can still release, and the merchant can
    ///      still refund, at any time.
    function dispute(bytes32 invoiceId) external {
        Invoice storage inv = invoices[invoiceId];
        if (inv.state == InvoiceState.None) revert InvoiceNotFound();
        if (msg.sender != inv.payer) revert NotPayer();
        if (inv.state != InvoiceState.Delivered) revert WrongState();
        if (inv.disputed) revert AlreadyDisputed();
        inv.disputed = true;
        inv.deliveredAt = uint64(block.timestamp);
        emit InvoiceDisputed(invoiceId, msg.sender);
    }

    /// @notice Releases escrow to the merchant payout address.
    /// @dev The payer may release any time after funding. The merchant may claim once the
    ///      dispute window after delivery has passed, or after the delivery deadline when
    ///      the payer never acted and delivery was marked.
    function release(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = invoices[invoiceId];
        if (inv.state == InvoiceState.None) revert InvoiceNotFound();
        if (inv.state != InvoiceState.Funded && inv.state != InvoiceState.Delivered) revert WrongState();

        bool payerRelease = msg.sender == inv.payer;
        bool merchantClaim = msg.sender == inv.merchant && inv.state == InvoiceState.Delivered
            && block.timestamp >= uint256(inv.deliveredAt) + inv.disputeWindow;
        if (!payerRelease && !merchantClaim) {
            if (msg.sender != inv.payer && msg.sender != inv.merchant) revert NotPayer();
            revert WrongState();
        }

        inv.state = InvoiceState.Released;
        address payout = merchants[inv.merchant].payout;
        if (!token.transfer(payout, inv.amount)) revert TransferFailed();
        emit InvoiceReleased(invoiceId, inv.merchant, inv.amount);
    }

    /// @notice Refunds the payer. The merchant may refund any time while funded; the payer
    ///         may reclaim after the delivery deadline if delivery was never marked.
    function refund(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = invoices[invoiceId];
        if (inv.state == InvoiceState.None) revert InvoiceNotFound();
        if (inv.state != InvoiceState.Funded && inv.state != InvoiceState.Delivered) revert WrongState();

        bool merchantRefund = msg.sender == inv.merchant;
        bool payerReclaim = msg.sender == inv.payer && inv.state == InvoiceState.Funded
            && block.timestamp > inv.deliveryDeadline;
        if (!merchantRefund && !payerReclaim) {
            if (msg.sender != inv.payer && msg.sender != inv.merchant) revert NotPayer();
            revert WrongState();
        }

        inv.state = InvoiceState.Refunded;
        if (!token.transfer(inv.payer, inv.amount)) revert TransferFailed();
        emit InvoiceRefunded(invoiceId, inv.payer, inv.amount);
    }

    function setPaymentsPaused(bool paused) external onlyOwner {
        paymentsPaused = paused;
        emit PaymentsPausedSet(paused);
    }

    function invoiceState(bytes32 invoiceId) external view returns (InvoiceState) {
        return invoices[invoiceId].state;
    }
}
