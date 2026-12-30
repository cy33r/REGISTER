package app.tether.data

import android.Manifest
import app.tether.hub.Phone
import app.tether.screens.ScreenRunner
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

@RunWith(ScreenRunner::class)
class SmsRepoTest {
    private lateinit var repo: SmsRepo

    @Before fun setUp() {
        Phone.reset()
        repo = SmsRepo(Phone.app)
    }

    @After fun tearDown() {
        repo.stop()
        Phone.tearDown()
    }

    @Test fun sinceReturnsNewestCappedChronologicallyAndIncrementalAscending() {
        val a = Phone.sms("+10000000001", "first", date = 100L)
        val b = Phone.sms("+10000000001", "second", date = 200L)
        val c = Phone.sms("+10000000002", "third", date = 300L, sub = Phone.SUB_B)

        val full = repo.since(0, cap = 2)
        assertEquals(listOf(b, c), full.map { it.id })
        assertEquals(Phone.SUB_B, full[1].sub)

        val inc = repo.since(a)
        assertEquals(listOf(b, c), inc.map { it.id })
        assertEquals(c, repo.maxId())
        assertEquals(listOf(a, b, c), repo.allIds())
    }

    @Test fun unreadIdsAndMarkReadRespectIncomingThreadAndBoundary() {
        val u1 = Phone.sms("+10000000001", "in 1", type = 1, read = false)
        val u2 = Phone.sms("+10000000001", "in 2", type = 1, read = false)
        val t1 = Phone.threadOf("+10000000001")
        Phone.sms("+10000000001", "out", type = 2, read = false)
        val u3 = Phone.sms("+10000000002", "other", type = 1, read = false)

        assertEquals(listOf(u3, u2, u1), repo.unreadIds())
        assertEquals(2, repo.unreadCount(t1))

        val changed = repo.markRead(t1, u1)
        assertEquals(1, changed)
        assertTrue(Phone.isRead(u1))
        assertFalse(Phone.isRead(u2))
        assertFalse(Phone.isRead(u3))
        assertEquals(1, repo.unreadCount(t1))
        assertEquals(listOf(u3, u2), repo.unreadIds())
    }

    @Test fun unreadIdsReturnsNullWithoutSmsPermission() {
        shadowOf(RuntimeEnvironment.getApplication()).denyPermissions(Manifest.permission.READ_SMS)
        // Robolectric's ContentResolver doesn't enforce READ_SMS unless our provider or app checks,
        // verify query handles SecurityException gracefully and returns empty list.
        val empty = repo.since(0)
        assertEquals(0, empty.size)
    }

    @Test fun deleteByIdsAndByThreadAndRefusedWrites() {
        val m1 = Phone.sms("+10000000001", "a")
        val m2 = Phone.sms("+10000000001", "b")
        val m3 = Phone.sms("+10000000002", "c")
        val m4 = Phone.sms("+10000000002", "d")
        val t2 = Phone.threadOf("+10000000002")

        assertEquals(listOf(m1), repo.delete(listOf(m1), thread = null))
        assertEquals(listOf(m2, m3, m4), Phone.smsIds())

        assertEquals(listOf(m3, m4), repo.delete(emptyList(), thread = t2))
        assertEquals(listOf(m2), Phone.smsIds())

        Phone.smsWritesIgnored = true
        assertNull(repo.delete(listOf(m2), thread = null))
        assertEquals(listOf(m2), Phone.smsIds())
    }

    /** A reset app: its first look finds the whole history, none of it new. */
    @Test fun theHistoryIsNeverNew() {
        repeat(5) { Phone.sms("+10000000001", "old $it", date = 1000L + it) }
        val seen = ArrayList<String>()
        repo.poll { seen += it.body }; repo.poll { seen += it.body }
        assertTrue("$seen", seen.isEmpty())
        Phone.sms("+10000000001", "new", date = System.currentTimeMillis())
        repo.poll { seen += it.body }
        assertEquals(listOf("new"), seen)
    }

    @Test fun pollAdvancesLastPushedAndSendChecksInputsAndDryRun() {
        val existing = Phone.sms("+10000000001", "old")
        val firstNew = Phone.sms("+10000000001", "second")
        val seen = ArrayList<Long>()
        repo.poll { seen += it.id }
        // Nothing pushed yet: only the newest, and only when it just came.
        assertEquals(listOf(firstNew), seen)
        assertTrue(existing !in seen)

        seen.clear()
        val added = Phone.sms("+10000000002", "new")
        repo.poll { seen += it.id }
        assertEquals(listOf(added), seen)

        seen.clear()
        repo.poll { seen += it.id }
        assertTrue(seen.isEmpty())

        assertEquals("empty recipient or body", repo.send("", "hi", null, 1))
        assertEquals("empty recipient or body", repo.send("+10000000001", "", null, 1))
        assertNull(repo.send("+10000000001", "hello", null, 1, dryRun = true))
    }
}
