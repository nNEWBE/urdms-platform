package com.urdms.server;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@SpringBootApplication
@EnableScheduling
public class UrdmsServerApplication {
    public static void main(String[] args) {
        SpringApplication.run(UrdmsServerApplication.class, args);
    }
}
