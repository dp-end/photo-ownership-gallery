// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

contract PhotoRegistry {
    address public immutable apiSigner;

    struct Record {
        address owner;
        uint256 timestamp;
    }

    mapping(bytes32 => Record) public records;

    event PhotoRegistered(bytes32 indexed photoHash, address indexed owner, uint256 timestamp);

    constructor(address _apiSigner) {
        apiSigner = _apiSigner;
    }

    function register(bytes32 photoHash, bytes calldata signature) external {
        require(records[photoHash].owner == address(0), "Already registered");

        bytes32 message = keccak256(abi.encodePacked(photoHash, msg.sender, address(this)));
        bytes32 ethSigned = MessageHashUtils.toEthSignedMessageHash(message);
        address recovered = ECDSA.recover(ethSigned, signature);
        require(recovered == apiSigner, "Invalid API signature");

        records[photoHash] = Record(msg.sender, block.timestamp);
        emit PhotoRegistered(photoHash, msg.sender, block.timestamp);
    }
}
