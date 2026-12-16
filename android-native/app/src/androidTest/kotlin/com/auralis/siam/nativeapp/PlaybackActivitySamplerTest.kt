package com.auralis.siam.nativeapp

import app.auralis.core.AuralisSession
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlaybackActivitySamplerTest {
    @Test fun musicQualifiesOnceAtHalfOfAShortTrack() = AuralisSession(null, null).use { policy ->
        val sampler = PlaybackActivitySampler(video = false, policy = policy)
        assertNull(sampler.sample(0, 0, 4000, 1f))
        assertEquals(ActivitySample(1000, false), sampler.sample(1000, 1000, 4000, 1f))
        assertEquals(ActivitySample(1000, true), sampler.sample(2000, 2000, 4000, 1f))
        assertEquals(ActivitySample(1000, false), sampler.sample(3000, 3000, 4000, 1f))
    }

    @Test fun seeksAndSuspendedIntervalsDoNotCountAtDoubleSpeed() = AuralisSession(null, null).use { policy ->
        val sampler = PlaybackActivitySampler(video = true, policy = policy)
        assertNull(sampler.sample(0, 0, 100_000, 2f))
        assertEquals(ActivitySample(1000, true), sampler.sample(1000, 2000, 100_000, 2f))
        assertNull(sampler.sample(2000, 80_000, 100_000, 2f))
        assertNull(sampler.sample(8000, 82_000, 100_000, 2f))
        sampler.resetPosition()
        assertNull(sampler.sample(8500, 65_000, 100_000, 2f))
        assertEquals(ActivitySample(500, false), sampler.sample(9000, 66_000, 100_000, 2f))
    }
}
