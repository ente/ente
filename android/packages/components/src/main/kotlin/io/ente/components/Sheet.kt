package io.ente.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
public fun ModalSheet(
    title: String,
    dismissed: () -> Unit,
    content: @Composable (leave: (() -> Unit) -> Unit) -> Unit,
) {
    val scope = rememberCoroutineScope()
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    fun leave(action: () -> Unit) {
        scope.launch {
            state.hide()
            dismissed()
            action()
        }
    }
    ModalBottomSheet(
        onDismissRequest = dismissed,
        sheetState = state,
        containerColor = LocalEntePalette.current.background,
        dragHandle = null,
    ) {
        SheetContent(
            title,
            Modifier.verticalScroll(rememberScrollState()),
            dismiss = { leave {} },
        ) {
            content(::leave)
        }
    }
}

@Composable
public fun SheetContent(
    title: String,
    modifier: Modifier = Modifier,
    message: String? = null,
    back: (() -> Unit)? = null,
    dismiss: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    val palette = LocalEntePalette.current
    Column(modifier.background(palette.background).padding(EnteSpacing.xl)) {
        SheetHeader(
            title,
            leading =
                back?.let { onBack ->
                    {
                        IconAction(onBack, kind = IconActionKind.Circular) {
                            Icon(
                                painterResource(R.drawable.component_back),
                                Strings.back,
                                Modifier.size(24.dp),
                            )
                        }
                    }
                },
            trailing =
                dismiss?.let { onDismiss ->
                    {
                        IconAction(onDismiss, kind = IconActionKind.Circular) {
                            Icon(
                                painterResource(R.drawable.component_close),
                                Strings.close,
                                Modifier.size(18.dp),
                            )
                        }
                    }
                },
        )
        Spacer(Modifier.height(EnteSpacing.lg))
        if (message != null) {
            Text(message, style = EnteTypography.body, color = palette.mutedText)
            Spacer(Modifier.height(EnteSpacing.lg))
        }
        content()
    }
}
