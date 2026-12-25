package org.twopchat.twopchat_preview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class PreviewIdentityFailureTest {
    @Test
    fun classifiesNativeLoadFailuresBySafeCode() {
        fun code(message: String) = previewFailureCode(
            IllegalStateException("wrapper", UnsatisfiedLinkError(message)),
        )

        assertEquals(
            "native-load-not-found",
            code("dlopen failed: library \"lib2pchat_preview.so\" not found"),
        )
        assertEquals(
            "native-load-symbol",
            code("dlopen failed: cannot locate symbol \"EngineClient\" referenced by \"/data/app/lib2pchat_preview.so\""),
        )
        assertEquals(
            "native-load-abi",
            code("dlopen failed: \"/data/app/lib2pchat_preview.so\" is 32-bit instead of 64-bit"),
        )
        assertEquals(
            "native-load-alignment",
            code("dlopen failed: \"/data/app/lib2pchat_preview.so\" is not PAGE(16384)-aligned"),
        )
        assertEquals(
            "native-load-format",
            code("dlopen failed: \"/data/app/lib2pchat_preview.so\" has bad ELF magic"),
        )
        assertEquals(
            "native-load-denied",
            code("dlopen failed: library \"lib2pchat_preview.so\" is not accessible for the namespace \"classloader-namespace\""),
        )
        assertEquals(
            "native-jni-missing",
            code("No implementation found for java.lang.String org.twopchat.twopchat_preview.PreviewIdentity.openEngineNative(byte[], java.lang.String)"),
        )
    }

    @Test
    fun doesNotLeakNativeFailureMessageOrPath() {
        val error = IllegalStateException(
            "wrapper",
            UnsatisfiedLinkError("/private/path/lib2pchat_preview.so"),
        )

        val code = previewFailureCode(error)
        assertEquals("native-load-other", code)
        assertFalse(code.contains("private"))
        assertFalse(code.contains("/"))
    }

    @Test
    fun keepsWrappedNativeFailureCode() {
        val error = PreviewIdentityFailure(
            "native-load-not-found",
            UnsatisfiedLinkError("dlopen failed: library \"lib2pchat_preview.so\" not found"),
        )

        assertEquals("native-load-not-found", previewFailureCode(error))
    }

    @Test
    fun classifiesIdentityFailuresBySafeCode() {
        val error = IllegalStateException("wrapper", PreviewIdentityFailure("identity-key"))

        assertEquals("identity-key", previewFailureCode(error))
    }

    @Test
    fun classifiesMissingClassWithoutNativeCause() {
        assertEquals(
            "native-class",
            previewFailureCode(NoClassDefFoundError("org.example.Missing")),
        )
    }

    @Test
    fun usesGenericCodeForUnexpectedFailures() {
        assertEquals("identity", previewFailureCode(IllegalStateException("private details")))
    }
}
