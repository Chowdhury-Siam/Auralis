package com.auralis.siam

import android.content.ContentResolver
import android.database.Cursor
import android.net.Uri
import java.io.Closeable
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document

/** Reads only the directory selected through the Storage Access Framework. */
internal class DeviceDocumentTree(private val resolver: ContentResolver) {
    private data class Directory(val id: String, val cursor: Cursor)

    private val directories = ArrayDeque<Directory>()
    private val batch = mutableSetOf<String>()
    private val files = mutableListOf<Closeable>()
    private var tree: Uri? = null
    private var generation = 0L

    fun open(folder: String): Long {
        val uri = Uri.parse(folder)
        require(DocumentsContract.isTreeUri(uri))
        require(resolver.persistedUriPermissions.any { it.isReadPermission && it.uri == uri })
        val root = DocumentsContract.getTreeDocumentId(uri)
        close()
        tree = uri
        try {
            directories.addLast(Directory(root, children(uri, root)))
        } catch (error: Exception) {
            close()
            throw error
        }
        return ++generation
    }

    fun read(scan: Long): Map<String, Any> {
        val uri = requireNotNull(tree)
        require(generation == scan)
        releaseFiles()
        batch.clear()
        val rows = ArrayList<Map<String, Any?>>(16)
        // Keep a call bounded even when traversing a chain of empty directories.
        repeat(256) {
            if (directories.isEmpty() || rows.size == 16) return result(rows)
            val directory = directories.last()
            val cursor = directory.cursor
            if (!cursor.moveToNext()) {
                directories.removeLast().cursor.close()
                return@repeat
            }
            val id = cursor.getString(0) ?: return@repeat
            if (cursor.getString(2) == Document.MIME_TYPE_DIR) {
                if (directories.none { it.id == id }) {
                    require(directories.size < 128)
                    directories.addLast(Directory(id, children(uri, id)))
                }
                return@repeat
            }
            val name = cursor.getString(1) ?: return@repeat
            val document = DocumentsContract.buildDocumentUriUsingTree(uri, id).toString()
            if (name.length > 512 || document.length > 1024) return@repeat
            batch.add(document)
            rows.add(mapOf(
                "uri" to document,
                "name" to name,
                "size" to if (cursor.isNull(3)) null else cursor.getLong(3),
                "modified" to if (cursor.isNull(4)) null else cursor.getLong(4),
            ))
        }
        return result(rows)
    }

    fun openFiles(scan: Long, uris: List<String>, ranges: Boolean = false): Map<String, Any> {
        require(tree != null && generation == scan)
        require(uris.size <= 16 && uris.all(batch::contains))
        releaseFiles()
        return buildMap {
            for (uri in uris) {
                val document = Uri.parse(uri)
                try {
                    if (ranges) {
                        val asset = resolver.openAssetFileDescriptor(document, "r") ?: continue
                        files.add(asset)
                        put(uri, mapOf(
                            "fd" to asset.parcelFileDescriptor.fd,
                            "start" to asset.startOffset,
                            "length" to asset.declaredLength.takeIf { it >= 0 },
                        ))
                    } else {
                        val file = resolver.openFileDescriptor(document, "r") ?: continue
                        files.add(file)
                        put(uri, file.fd)
                    }
                } catch (_: Exception) {
                    // Metadata from another readable document can still be indexed.
                }
            }
        }
    }

    fun close(scan: Long? = null) {
        if (scan != null && generation != scan) return
        releaseFiles()
        batch.clear()
        while (directories.isNotEmpty()) directories.removeLast().cursor.close()
        tree = null
    }

    private fun releaseFiles() {
        for (file in files) {
            try {
                file.close()
            } catch (_: java.io.IOException) {
                // Keep releasing the rest of the batch.
            }
        }
        files.clear()
    }

    private fun result(rows: List<Map<String, Any?>>): Map<String, Any> =
        mapOf("rows" to rows, "done" to directories.isEmpty())

    private fun children(uri: Uri, id: String): Cursor {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, id)
        return resolver.query(children, arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE,
            Document.COLUMN_LAST_MODIFIED,
        ), null, null, null) ?: throw java.io.IOException("Document folder is unavailable")
    }
}
