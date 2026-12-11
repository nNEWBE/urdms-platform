package com.urdms.server.config;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.servlet.config.annotation.ResourceHandlerRegistry;
import org.springframework.web.servlet.config.annotation.ViewControllerRegistry;
import org.springframework.web.servlet.config.annotation.WebMvcConfigurer;

import java.nio.file.Path;

/** Serves the Flutter web controller build so the whole system is reachable from one URL. */
@Configuration
public class WebConfig implements WebMvcConfigurer {
    private final String webRoot;

    public WebConfig(@Value("${urdms.web-root}") String webRoot) {
        this.webRoot = Path.of(webRoot).toAbsolutePath().normalize().toUri().toString();
    }

    @Override
    public void addResourceHandlers(ResourceHandlerRegistry registry) {
        registry.addResourceHandler("/**").addResourceLocations(webRoot, "classpath:/static/");
    }

    @Override
    public void addViewControllers(ViewControllerRegistry registry) {
        // "/" is the public landing page (downloads); the Flutter web console lives under /app/.
        registry.addViewController("/").setViewName("forward:/index.html");
        registry.addRedirectViewController("/app", "/app/");
        registry.addViewController("/app/").setViewName("forward:/app/index.html");
    }
}
