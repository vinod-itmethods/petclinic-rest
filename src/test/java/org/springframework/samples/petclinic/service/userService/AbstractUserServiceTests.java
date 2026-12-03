package org.springframework.samples.petclinic.service.userService;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.MockitoAnnotations;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.samples.petclinic.model.User;
import org.springframework.samples.petclinic.service.UserService;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.context.WebApplicationContext;

import static org.hamcrest.CoreMatchers.is;
import static org.hamcrest.MatcherAssert.assertThat;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.httpBasic;
import static org.springframework.security.test.web.servlet.setup.SecurityMockMvcConfigurers.springSecurity;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@Transactional
public abstract class AbstractUserServiceTests {

    @Autowired
    private UserService userService;

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @Autowired
    private PasswordEncoder passwordEncoder;

    @Autowired
    private WebApplicationContext context;

    private MockMvc mockMvc;

    @BeforeEach
    public void init() {
        MockitoAnnotations.openMocks(this);
        mockMvc = MockMvcBuilders.webAppContextSetup(context).apply(springSecurity()).build();
    }

    @Test
    public void shouldAddUser() throws Exception {
        User user = new User();
        user.setUsername("username");
        user.setPassword("password");
        user.setEnabled(true);
        user.addRole("OWNER_ADMIN");

        userService.saveUser(user);
        assertThat(user.getRoles().parallelStream().allMatch(role -> role.getName().startsWith("ROLE_")), is(true));
        assertThat(user.getRoles().parallelStream().allMatch(role -> role.getUser() != null), is(true));

        String storedPassword = jdbcTemplate.queryForObject(
            "select password from users where username=?", String.class, user.getUsername());
        assertNotEquals("password", storedPassword);
        assertTrue(storedPassword.startsWith("{bcrypt}"));
        assertTrue(passwordEncoder.matches("password", storedPassword));
        mockMvc.perform(get("/api/owners").with(httpBasic(user.getUsername(), "password")))
            .andExpect(status().isOk());
        mockMvc.perform(get("/api/owners").with(httpBasic(user.getUsername(), "wrong-password")))
            .andExpect(status().isUnauthorized());
    }

    @Test
    public void shouldAuthenticateSeedUser() throws Exception {
        mockMvc.perform(get("/api/owners").with(httpBasic("admin", "admin")))
            .andExpect(status().isOk());
    }

    @Test
    public void shouldAuthenticateExistingBareBcryptPassword() throws Exception {
        String legacyPassword = new BCryptPasswordEncoder().encode("admin");
        jdbcTemplate.update("update users set password=? where username=?", legacyPassword, "admin");

        mockMvc.perform(get("/api/owners").with(httpBasic("admin", "admin")))
            .andExpect(status().isOk());
        mockMvc.perform(get("/api/owners").with(httpBasic("admin", "wrong-password")))
            .andExpect(status().isUnauthorized());
    }
}
