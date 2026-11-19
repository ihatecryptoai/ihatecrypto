import Testing
import WalletCore

/// An address's shape decides Send's mint path, the pasted-address warning and the guard's patterns (AddressCheck).
@Test func anAddressIsKnownByItsShape() {
    #expect(AddressCheck.isSolana(SolanaMint.usdc) && AddressCheck.isSolana(SolanaMint.wsol))
    // Base58 has no 0, O, I or l: one of them makes it not an address, and so does a length outside 32–44.
    #expect(!AddressCheck.isSolana("0" + SolanaMint.usdc.dropFirst()) && !AddressCheck.isSolana("O" + SolanaMint.usdc.dropFirst()))
    #expect(!AddressCheck.isSolana("l" + SolanaMint.usdc.dropFirst()) && !AddressCheck.isSolana(String(SolanaMint.usdc.prefix(31))))
    #expect(!AddressCheck.isSolana(SolanaMint.usdc + "xyz"))
    #expect(AddressCheck.isEVM(EVMUSDC.base) && !AddressCheck.isEVM(String(EVMUSDC.base.dropLast())) && !AddressCheck.isEVM(SolanaMint.usdc))
    #expect(AddressCheck.containsAddress("send 5 to \(EVMUSDC.base) please") && AddressCheck.containsAddress("mint: \(SolanaMint.usdc)."))
    #expect(!AddressCheck.containsAddress("send 5 USDC to Mom on Base"))
}
