package com.auralis.siam.nativeapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LoginNumberTest {
    private val bangladesh = LoginCountry("BD", "Bangladesh", "Bangladesh", "880")

    @Test fun internationalNumberOverridesCountry() {
        assertEquals("+44123456789", internationalLoginNumber("+44 1234-56789", bangladesh))
        assertEquals("+44123456789", internationalLoginNumber("0044 (1234) 56789", null))
    }

    @Test fun countryPrefixAndValidation() {
        assertEquals("+8801712345678", internationalLoginNumber("1712 345678", bangladesh))
        assertNull(internationalLoginNumber("1712345678", null))
        assertNull(internationalLoginNumber("+0123456789", null))
        assertNull(internationalLoginNumber("+1234", null))
        assertNull(internationalLoginNumber("+1234567890123456", null))
    }
}
