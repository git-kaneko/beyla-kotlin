package com.example.orderapi

import org.springframework.core.task.AsyncTaskExecutor
import org.springframework.core.task.SimpleAsyncTaskExecutor
import org.springframework.core.task.support.TaskExecutorAdapter
import org.springframework.scheduling.concurrent.ThreadPoolTaskExecutor
import java.util.concurrent.Executors

fun fetchExecutor(props: AppProperties, applicationTaskExecutor: AsyncTaskExecutor): AsyncTaskExecutor =
    when (props.executorMode) {
        ExecutorMode.SPRING_DEFAULT -> applicationTaskExecutor
        ExecutorMode.JDK_VT_PER_TASK -> TaskExecutorAdapter(Executors.newVirtualThreadPerTaskExecutor())
        ExecutorMode.PLATFORM_PER_TASK -> SimpleAsyncTaskExecutor("platform-per-task-")
        ExecutorMode.FIXED_POOL -> ThreadPoolTaskExecutor().apply {
            corePoolSize = props.workerPoolSize
            maxPoolSize = props.workerPoolSize
            setThreadNamePrefix("fixed-pool-")
            initialize()
        }
    }
