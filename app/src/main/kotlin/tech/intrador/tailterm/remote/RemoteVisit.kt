package tech.intrador.tailterm.remote

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelStore
import tech.intrador.tailterm.Machine

/** One visit to a Machine's remote screen: the exact Machine and the store for its ViewModel. */
internal class RemoteVisit(val machine: Machine, val viewModelStore: ViewModelStore)

/**
 * Keeps the current remote visit across rotation and dark-mode changes. Each visit owns its
 * ViewModel store, so leaving clears the session and password state without touching the rest of
 * the app, and a later visit starts from the default port.
 */
internal class RemoteNavigationViewModel : ViewModel() {
    var visit by mutableStateOf<RemoteVisit?>(null)
        private set

    fun open(machine: Machine) {
        visit?.viewModelStore?.clear()
        visit = RemoteVisit(machine, ViewModelStore())
    }

    fun close() {
        visit?.viewModelStore?.clear()
        visit = null
    }

    override fun onCleared() {
        visit?.viewModelStore?.clear()
    }
}
