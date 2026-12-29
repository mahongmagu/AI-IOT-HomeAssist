package com.mh.ai_iot_android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import com.mh.ai_iot_android.ui.screen.DeviceDetailScreen
import com.mh.ai_iot_android.ui.screen.MainScreen
import com.mh.ai_iot_android.ui.theme.AIIoTTheme

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            AIIoTTheme {
                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = MaterialTheme.colorScheme.background
                ) {
                    val navController = rememberNavController()
                    NavHost(
                        navController = navController,
                        startDestination = "main"
                    ) {
                        composable("main") {
                            MainScreen(
                                onNavigateToDetail = { groupName ->
                                    navController.navigate("detail/$groupName")
                                }
                            )
                        }
                        composable("detail/{groupName}") { backStackEntry ->
                            val groupName = backStackEntry.arguments?.getString("groupName") ?: ""
                            DeviceDetailScreen(
                                groupName = groupName,
                                onNavigateBack = { navController.popBackStack() }
                            )
                        }
                    }
                }
            }
        }
    }
}