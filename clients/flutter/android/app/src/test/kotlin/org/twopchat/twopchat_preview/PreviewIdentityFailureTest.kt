package org.twopchat.twopchat_preview

import org.junit.Assert.assertEquals
import org.junit.Test

class PreviewIdentityFailureTest {
    @Test
    fun classifiesMissingNativeLibraryWithoutLeakingTheMessage() {
        val error = IllegalStateException("wrapper", UnsatisfiedLinkError("/private/path/lib2pchat_preview.so"))

        assertEquals("native-library", previewFailureCode(error))
    }

    @Test
    fun classifiesIdentityFailuresBySafeCode() {
        val error = IllegalStateException("wrapper", PreviewIdentityFailure("identity-key"))

        assertEquals("identity-key", previewFailureCode(error))
    }

    @Test
    fun usesGenericCodeForUnexpectedFailures() {
        assertEquals("identity", previewFailureCode(IllegalStateException("private details")))
    }
}
