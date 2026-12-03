package org.springframework.samples.petclinic.service.userService;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.samples.petclinic.model.User;
import org.springframework.samples.petclinic.service.UserService;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;

import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

@SpringBootTest(properties = {
    "petclinic.security.enable=false",
    "spring.datasource.url=jdbc:h2:mem:security-disabled;DB_CLOSE_DELAY=-1;DB_CLOSE_ON_EXIT=FALSE",
    "spring.h2.console.enabled=false"
})
@ActiveProfiles({"h2", "jdbc"})
@Transactional
class UserServiceSecurityDisabledTests {

    @Autowired
    private UserService userService;

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @Autowired
    private PasswordEncoder passwordEncoder;

    @Test
    void shouldHashPasswordWhenAuthenticationIsDisabled() {
        User user = new User();
        user.setUsername("security-disabled-user");
        user.setPassword("password");
        user.setEnabled(true);
        user.addRole("OWNER_ADMIN");

        userService.saveUser(user);

        String storedPassword = jdbcTemplate.queryForObject(
            "select password from users where username=?", String.class, user.getUsername());
        assertNotEquals("password", storedPassword);
        assertTrue(storedPassword.startsWith("{bcrypt}"));
        assertTrue(passwordEncoder.matches("password", storedPassword));
    }
}
